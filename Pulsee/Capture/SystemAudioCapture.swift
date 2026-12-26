import AVFoundation
import CoreAudio
import CoreMedia
import Foundation
import ScreenCaptureKit

public enum SystemAudioBackendKind: String, Sendable {
    case coreAudioProcessTap = "Core Audio Process Tap"
    case screenCaptureKit = "ScreenCaptureKit Audio-Only"
}

public enum SystemAudioDiagnostic: Sendable {
    case started(SystemAudioBackendKind)
    case deviceChanged(String)
    case suspectedPermissionDenied
    case activeAudioDetected
    case error(String)
}

private protocol SystemAudioBackend: AnyObject, Sendable {
    var kind: SystemAudioBackendKind { get }
    func start() async throws
    func stop()
}

/// Captures system/meeting audio ("Them") bot-free.
/// Uses Core Audio Process Taps on macOS 14.2+ (no screen recording overhead)
/// and falls back gracefully to ScreenCaptureKit (2x2 video, audio enabled) on macOS 13.0–14.1.
public final class SystemAudioCapture: @unchecked Sendable {
    private let stateLock = NSLock()
    private var backend: SystemAudioBackend?
    private var continuation: AsyncStream<AudioChunk>.Continuation?
    private var levelHandler: (@Sendable (Float) -> Void)?
    private var diagnosticHandler: (@Sendable (SystemAudioDiagnostic) -> Void)?

    public init() {}

    public func setHandlers(
        onLevel: (@Sendable (Float) -> Void)?,
        onDiagnostic: (@Sendable (SystemAudioDiagnostic) -> Void)?
    ) {
        stateLock.lock()
        self.levelHandler = onLevel
        self.diagnosticHandler = onDiagnostic
        stateLock.unlock()
    }

    public func start() async throws -> (stream: AsyncStream<AudioChunk>, backend: SystemAudioBackendKind) {
        stop()

        var streamContinuation: AsyncStream<AudioChunk>.Continuation!
        let stream = AsyncStream<AudioChunk>(bufferingPolicy: .bufferingNewest(32)) { cont in
            streamContinuation = cont
        }

        let (onLevel, onDiag): ((@Sendable (Float) -> Void)?, (@Sendable (SystemAudioDiagnostic) -> Void)?) = stateLock.withLock {
            self.continuation = streamContinuation
            return (self.levelHandler, self.diagnosticHandler)
        }

        let chunkHandler: @Sendable (AudioChunk) -> Void = { [weak self] chunk in
            self?.emitChunk(chunk)
        }
        let meterHandler: @Sendable (Float) -> Void = { level in
            onLevel?(level)
        }
        let diagHandler: @Sendable (SystemAudioDiagnostic) -> Void = { diag in
            onDiag?(diag)
        }

        if #available(macOS 14.2, *) {
            let tapBackend = CoreAudioProcessTapBackend(
                onChunk: chunkHandler,
                onLevel: meterHandler,
                onDiagnostic: diagHandler
            )
            do {
                try await tapBackend.start()
                stateLock.withLock {
                    self.backend = tapBackend
                }
                diagHandler(.started(.coreAudioProcessTap))
                return (stream, .coreAudioProcessTap)
            } catch {
                tapBackend.stop()
                diagHandler(.error("Core Audio Process Tap unavailable (\(error.localizedDescription)); falling back to ScreenCaptureKit."))
            }
        }

        let sckBackend = ScreenCaptureKitAudioBackend(
            onChunk: chunkHandler,
            onLevel: meterHandler,
            onDiagnostic: diagHandler
        )
        try await sckBackend.start()
        stateLock.withLock {
            self.backend = sckBackend
        }
        diagHandler(.started(.screenCaptureKit))
        return (stream, .screenCaptureKit)
    }

    public func stop() {
        stateLock.lock()
        let activeBackend = backend
        let activeCont = continuation
        backend = nil
        continuation = nil
        stateLock.unlock()

        activeBackend?.stop()
        activeCont?.finish()
        levelHandler?(0)
    }

    private func emitChunk(_ chunk: AudioChunk) {
        stateLock.lock()
        let cont = continuation
        stateLock.unlock()
        cont?.yield(chunk)
    }
}

// MARK: - Core Audio Process Tap Backend (macOS 14.2+)

@available(macOS 14.2, *)
private final class CoreAudioProcessTapBackend: SystemAudioBackend, @unchecked Sendable {
    let kind: SystemAudioBackendKind = .coreAudioProcessTap

    private let onChunk: @Sendable (AudioChunk) -> Void
    private let onLevel: @Sendable (Float) -> Void
    private let onDiagnostic: @Sendable (SystemAudioDiagnostic) -> Void

    private let controlQueue = DispatchQueue(label: "com.pulsee.systemaudio.tap.control", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.pulsee.systemaudio.tap.io", qos: .userInteractive)
    private let drainQueue = DispatchQueue(label: "com.pulsee.systemaudio.tap.drain", qos: .utility)

    private let ringBuffer = RealTimeAudioRingBuffer(capacity: 48_000 * 10)
    private let resampler = AudioResampler()
    private let accumulator = AudioChunkAccumulator(speaker: .them)

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var observedOutputDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)

    private var tapSampleRate: Double = 48_000.0
    private var tapChannelCount: UInt32 = 2
    private var tapIsInterleaved: Bool = true
    private var drainTimer: DispatchSourceTimer?
    private var rebuildWorkItem: DispatchWorkItem?
    private var isRunning = false
    private var consecutiveZeroFrames: Int64 = 0
    private var reportedActiveAudio = false
    private var reportedSuspectedDenied = false

    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private var sampleRateListenerBlock: AudioObjectPropertyListenerBlock?

    init(
        onChunk: @escaping @Sendable (AudioChunk) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void,
        onDiagnostic: @escaping @Sendable (SystemAudioDiagnostic) -> Void
    ) {
        self.onChunk = onChunk
        self.onLevel = onLevel
        self.onDiagnostic = onDiagnostic
    }

    deinit {
        stop()
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            controlQueue.async {
                do {
                    self.isRunning = true
                    self.consecutiveZeroFrames = 0
                    self.reportedActiveAudio = false
                    self.reportedSuspectedDenied = false
                    try self.buildPipeline()
                    self.installHardwareListeners()
                    self.startDrainLoop()
                    cont.resume()
                } catch {
                    self.teardownPipeline()
                    self.isRunning = false
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        let flushChunk: AudioChunk? = controlQueue.sync {
            isRunning = false
            rebuildWorkItem?.cancel()
            rebuildWorkItem = nil
            removeHardwareListeners()
            stopDrainLoop()
            teardownPipeline()
            ringBuffer.reset()
            resampler.reset()
            return accumulator.flush()
        }
        if let flushChunk {
            onChunk(flushChunk)
        }
    }

    private func buildPipeline() throws {
        teardownPipeline()

        let outputDeviceID = try Self.defaultOutputDeviceID()
        let outputUID = try Self.deviceUID(of: outputDeviceID)

        // Exclude our own PID so Pulsee never loops its own audio back into the tap.
        var excludedProcesses: [AudioObjectID] = []
        if let selfObjectID = Self.translatePIDToProcessObject(ProcessInfo.processInfo.processIdentifier) {
            excludedProcesses.append(selfObjectID)
        }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcesses)
        description.uuid = UUID()
        description.muteBehavior = .unmuted

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTapID)
        guard tapStatus == noErr, createdTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(tapStatus),
                userInfo: [NSLocalizedDescriptionKey: "AudioHardwareCreateProcessTap failed (\(tapStatus))."]
            )
        }
        tapID = createdTapID

        let asbd = try Self.readTapFormat(tapID: createdTapID)
        tapSampleRate = max(8_000.0, asbd.mSampleRate)
        tapChannelCount = max(1, asbd.mChannelsPerFrame)
        tapIsInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0

        let aggregateDict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Pulsee System Audio Tap",
            kAudioAggregateDeviceUIDKey: "com.pulsee.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString
                ]
            ]
        ]

        var createdAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDict as CFDictionary, &createdAggregateID)
        guard aggStatus == noErr, createdAggregateID != AudioObjectID(kAudioObjectUnknown) else {
            AudioHardwareDestroyProcessTap(createdTapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(aggStatus),
                userInfo: [NSLocalizedDescriptionKey: "AudioHardwareCreateAggregateDevice failed (\(aggStatus))."]
            )
        }
        aggregateID = createdAggregateID
        observedOutputDeviceID = outputDeviceID

        let ring = self.ringBuffer
        let channels = Int(self.tapChannelCount)
        let interleaved = self.tapIsInterleaved

        // Real-time IOProc callback: zero allocations, zero locks that block, zero I/O.
        var createdProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&createdProcID, createdAggregateID, ioQueue) { _, inputData, _, _, _ in
            let listPtr = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            guard !listPtr.isEmpty else { return }

            if interleaved {
                guard let mData = listPtr[0].mData else { return }
                let chCount = max(1, Int(listPtr[0].mNumberChannels > 0 ? listPtr[0].mNumberChannels : UInt32(channels)))
                let totalFloats = Int(listPtr[0].mDataByteSize) / MemoryLayout<Float>.size
                let frameCount = totalFloats / chCount
                guard frameCount > 0 else { return }
                let floats = mData.assumingMemoryBound(to: Float.self)
                if chCount == 1 {
                    ring.write(from: floats, count: frameCount)
                } else {
                    // Mix first stereo pair into a tiny stack-friendly chunk without heap allocs.
                    var scratch: (Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float,
                                  Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float,
                                  Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float,
                                  Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float) = (
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
                    )
                    withUnsafeMutableBytes(of: &scratch) { raw in
                        guard let out = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return }
                        var idx = 0
                        while idx < frameCount {
                            let batch = min(64, frameCount - idx)
                            for i in 0..<batch {
                                let base = (idx + i) * chCount
                                var sum: Float = 0
                                for c in 0..<chCount {
                                    sum += floats[base + c]
                                }
                                out[i] = sum / Float(chCount)
                            }
                            ring.write(from: out, count: batch)
                            idx += batch
                        }
                    }
                }
            } else {
                // Non-interleaved buffers: mix channels without heap allocation.
                guard let firstData = listPtr[0].mData else { return }
                let frameCount = Int(listPtr[0].mDataByteSize) / MemoryLayout<Float>.size
                guard frameCount > 0 else { return }
                let ch0 = firstData.assumingMemoryBound(to: Float.self)
                if listPtr.count == 1 {
                    ring.write(from: ch0, count: frameCount)
                } else if let secondData = listPtr[1].mData {
                    let ch1 = secondData.assumingMemoryBound(to: Float.self)
                    var scratch: (Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float,
                                  Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float,
                                  Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float,
                                  Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float, Float) = (
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
                        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
                    )
                    withUnsafeMutableBytes(of: &scratch) { raw in
                        guard let out = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return }
                        var idx = 0
                        while idx < frameCount {
                            let batch = min(64, frameCount - idx)
                            for i in 0..<batch {
                                out[i] = 0.5 * (ch0[idx + i] + ch1[idx + i])
                            }
                            ring.write(from: out, count: batch)
                            idx += batch
                        }
                    }
                }
            }
        }

        guard procStatus == noErr, let createdProcID else {
            teardownPipeline()
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(procStatus),
                userInfo: [NSLocalizedDescriptionKey: "AudioDeviceCreateIOProcIDWithBlock failed (\(procStatus))."]
            )
        }
        ioProcID = createdProcID

        let startStatus = AudioDeviceStart(createdAggregateID, createdProcID)
        guard startStatus == noErr else {
            teardownPipeline()
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(startStatus),
                userInfo: [NSLocalizedDescriptionKey: "AudioDeviceStart failed (\(startStatus))."]
            )
        }
    }

    private func teardownPipeline() {
        // Strict teardown order on controlQueue (never IOProc queue):
        // Stop -> DestroyIOProcID -> DestroyAggregateDevice -> DestroyProcessTap.
        if aggregateID != AudioObjectID(kAudioObjectUnknown), let procID = ioProcID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            ioProcID = nil
        }
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func startDrainLoop() {
        stopDrainLoop()
        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(deadline: .now() + .milliseconds(25), repeating: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            self?.drainRingBuffer()
        }
        drainTimer = timer
        timer.resume()
    }

    private func stopDrainLoop() {
        drainTimer?.cancel()
        drainTimer = nil
    }

    private func drainRingBuffer() {
        let samples = ringBuffer.read(maxFrames: 48_000)
        guard !samples.isEmpty else { return }

        let allExactZero = samples.allSatisfy { $0 == 0.0 }
        if allExactZero {
            consecutiveZeroFrames += Int64(samples.count)
            // After ~5 seconds of exact-zero silence, warn the UI that TCC permission may be denied.
            if !reportedActiveAudio && !reportedSuspectedDenied && consecutiveZeroFrames > Int64(tapSampleRate * 5.0) {
                reportedSuspectedDenied = true
                onDiagnostic(.suspectedPermissionDenied)
            }
        } else {
            consecutiveZeroFrames = 0
            if !reportedActiveAudio {
                reportedActiveAudio = true
                reportedSuspectedDenied = false
                onDiagnostic(.activeAudioDetected)
            }
        }

        let resampled = resampler.convertMonoSamples(samples, sourceSampleRate: tapSampleRate)
        guard !resampled.isEmpty else { return }

        let rms = AudioResampler.rmsLevel(of: resampled)
        onLevel(AudioResampler.normalizedLevel(rms: rms))

        let chunks = accumulator.append(samples: resampled)
        for chunk in chunks {
            onChunk(chunk)
        }
    }

    private func installHardwareListeners() {
        let systemID = AudioObjectID(kAudioObjectSystemObject)

        var outputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let outputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRebuild(reason: "Default output device changed")
        }
        defaultOutputListenerBlock = outputBlock
        AudioObjectAddPropertyListenerBlock(systemID, &outputAddress, controlQueue, outputBlock)

        var inputAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let inputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRebuild(reason: "Default input device changed")
        }
        defaultInputListenerBlock = inputBlock
        AudioObjectAddPropertyListenerBlock(systemID, &inputAddress, controlQueue, inputBlock)

        if observedOutputDeviceID != AudioObjectID(kAudioObjectUnknown) {
            var rateAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let rateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.scheduleRebuild(reason: "Output device sample rate changed")
            }
            sampleRateListenerBlock = rateBlock
            AudioObjectAddPropertyListenerBlock(observedOutputDeviceID, &rateAddress, controlQueue, rateBlock)
        }
    }

    private func removeHardwareListeners() {
        let systemID = AudioObjectID(kAudioObjectSystemObject)

        if let outputBlock = defaultOutputListenerBlock {
            var outputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemID, &outputAddress, controlQueue, outputBlock)
            defaultOutputListenerBlock = nil
        }

        if let inputBlock = defaultInputListenerBlock {
            var inputAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemID, &inputAddress, controlQueue, inputBlock)
            defaultInputListenerBlock = nil
        }

        if let rateBlock = sampleRateListenerBlock, observedOutputDeviceID != AudioObjectID(kAudioObjectUnknown) {
            var rateAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(observedOutputDeviceID, &rateAddress, controlQueue, rateBlock)
            sampleRateListenerBlock = nil
        }
    }

    private func scheduleRebuild(reason: String) {
        rebuildWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.onDiagnostic(.deviceChanged(reason))
            do {
                self.removeHardwareListeners()
                self.resampler.reset()
                try self.buildPipeline()
                self.installHardwareListeners()
            } catch {
                self.onDiagnostic(.error("Failed to rebuild system audio tap: \(error.localizedDescription)"))
            }
        }
        rebuildWorkItem = work
        controlQueue.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    // MARK: - Core Audio Helpers

    private static func defaultOutputDeviceID() throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        )
        guard status == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Unable to read default output device (\(status))."]
            )
        }
        return deviceID
    }

    private static func deviceUID(of deviceID: AudioObjectID) throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &cfUID)
        guard status == noErr, let uid = cfUID?.takeRetainedValue() else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Unable to read output device UID (\(status))."]
            )
        }
        return uid as String
    }

    private static func readTapFormat(tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var dataSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &dataSize, &asbd)
        guard status == noErr else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Unable to read tap format (\(status))."]
            )
        }
        return asbd
    }

    private static func translatePIDToProcessObject(_ pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pidValue = pid
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pidValue,
            &dataSize,
            &objectID
        )
        guard status == noErr, objectID != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        return objectID
    }
}

// MARK: - ScreenCaptureKit Fallback Backend (macOS 13.0–14.1)

private final class ScreenCaptureKitAudioBackend: NSObject, SystemAudioBackend, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let kind: SystemAudioBackendKind = .screenCaptureKit

    private let onChunk: @Sendable (AudioChunk) -> Void
    private let onLevel: @Sendable (Float) -> Void
    private let onDiagnostic: @Sendable (SystemAudioDiagnostic) -> Void

    private let sampleQueue = DispatchQueue(label: "com.pulsee.systemaudio.sck", qos: .userInitiated)
    private let resampler = AudioResampler()
    private let accumulator = AudioChunkAccumulator(speaker: .them)
    private var stream: SCStream?
    private var reportedActive = false

    init(
        onChunk: @escaping @Sendable (AudioChunk) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void,
        onDiagnostic: @escaping @Sendable (SystemAudioDiagnostic) -> Void
    ) {
        self.onChunk = onChunk
        self.onLevel = onLevel
        self.onDiagnostic = onDiagnostic
    }

    deinit {
        stop()
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let primaryDisplay = content.displays.first else {
            throw NSError(
                domain: "com.pulsee.audio",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "No display available for ScreenCaptureKit audio capture."]
            )
        }

        let selfBundleID = Bundle.main.bundleIdentifier
        let excludedApps = content.applications.filter { app in
            if let selfBundleID, app.bundleIdentifier == selfBundleID {
                return true
            }
            return app.processID == ProcessInfo.processInfo.processIdentifier
        }

        let filter = SCContentFilter(
            display: primaryDisplay,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        // Minimal video footprint for macOS 13.0–14.1 audio-only fallback.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        try await scStream.startCapture()
        self.stream = scStream
    }

    func stop() {
        let activeStream = stream
        stream = nil
        if let activeStream {
            Task {
                try? await activeStream.stopCapture()
            }
        }
        let flushChunk: AudioChunk? = sampleQueue.sync {
            resampler.reset()
            return accumulator.flush()
        }
        if let flushChunk {
            onChunk(flushChunk)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard let pcmBuffer = SampleBufferAudioConverter.makePCMBuffer(from: sampleBuffer) else { return }

        let resampled = resampler.convert(pcmBuffer)
        guard !resampled.isEmpty else { return }

        let rms = AudioResampler.rmsLevel(of: resampled)
        if !reportedActive && rms > 0 {
            reportedActive = true
            onDiagnostic(.activeAudioDetected)
        }
        onLevel(AudioResampler.normalizedLevel(rms: rms))

        let chunks = accumulator.append(samples: resampled)
        for chunk in chunks {
            onChunk(chunk)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onDiagnostic(.error("ScreenCaptureKit audio stream stopped: \(error.localizedDescription)"))
    }
}
