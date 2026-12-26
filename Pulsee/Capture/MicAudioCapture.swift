import AVFoundation
import CoreAudio
import Foundation

public enum MicDiagnostic: Sendable {
    case started(deviceName: String)
    case deviceSwitched(deviceName: String)
    case error(String)
}

/// Captures microphone audio ("Me") via AVAudioEngine with graceful recovery
/// when AirPods, Bluetooth headsets, or USB microphones connect/disconnect mid-call.
/// Intentionally does NOT enable `setVoiceProcessingEnabled(true)` because voice
/// processing conflicts with Core Audio Process Taps on macOS.
public final class MicAudioCapture: @unchecked Sendable {
    private let controlQueue = DispatchQueue(label: "com.pulsee.mic.control", qos: .userInitiated)
    private let processQueue = DispatchQueue(label: "com.pulsee.mic.process", qos: .utility)

    private var engine = AVAudioEngine()
    private let resampler = AudioResampler()
    private let accumulator = AudioChunkAccumulator(speaker: .me, silenceThresholdDB: -40.0)

    private var continuation: AsyncStream<AudioChunk>.Continuation?
    private var levelHandler: (@Sendable (Float) -> Void)?
    private var diagnosticHandler: (@Sendable (MicDiagnostic) -> Void)?

    private var isRunning = false
    private var configChangeObserver: NSObjectProtocol?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private var recoveryWorkItem: DispatchWorkItem?

    public init() {}

    deinit {
        stop()
    }

    public func setHandlers(
        onLevel: (@Sendable (Float) -> Void)?,
        onDiagnostic: (@Sendable (MicDiagnostic) -> Void)?
    ) {
        controlQueue.sync {
            self.levelHandler = onLevel
            self.diagnosticHandler = onDiagnostic
        }
    }

    public func start() throws -> AsyncStream<AudioChunk> {
        stop()

        var streamContinuation: AsyncStream<AudioChunk>.Continuation!
        let stream = AsyncStream<AudioChunk>(bufferingPolicy: .bufferingNewest(32)) { cont in
            streamContinuation = cont
        }

        try controlQueue.sync {
            self.continuation = streamContinuation
            self.isRunning = true
            self.installObservers()
            try self.configureAndStartEngine()
            let deviceName = Self.currentDefaultInputDeviceName()
            self.diagnosticHandler?(.started(deviceName: deviceName))
        }

        return stream
    }

    public func stop() {
        controlQueue.sync {
            isRunning = false
            recoveryWorkItem?.cancel()
            recoveryWorkItem = nil
            removeObservers()
            teardownEngine()
            let activeCont = continuation
            continuation = nil
            let flushed = processQueue.sync {
                resampler.reset()
                return accumulator.flush()
            }
            if let flushed {
                activeCont?.yield(flushed)
            }
            activeCont?.finish()
            levelHandler?(0)
        }
    }

    private func configureAndStartEngine() throws {
        teardownEngine()
        engine = AVAudioEngine()

        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw NSError(
                domain: "com.pulsee.mic",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "No valid microphone input format detected."]
            )
        }

        processQueue.sync {
            resampler.reset()
        }

        let procQueue = self.processQueue
        let resamp = self.resampler
        let accum = self.accumulator
        let onLevel = self.levelHandler
        let cont = self.continuation

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { buffer, _ in
            guard buffer.frameLength > 0 else { return }
            // Copy PCM samples immediately so AVAudioEngine can recycle its internal buffer safely.
            guard let copied = Self.copyBuffer(buffer) else { return }
            procQueue.async {
                let resampled = resamp.convert(copied)
                guard !resampled.isEmpty else { return }
                let rms = AudioResampler.rmsLevel(of: resampled)
                onLevel?(AudioResampler.normalizedLevel(rms: rms))
                let chunks = accum.append(samples: resampled)
                for chunk in chunks {
                    cont?.yield(chunk)
                }
            }
        }

        engine.prepare()
        try engine.start()
    }

    private func teardownEngine() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
    }

    private func installObservers() {
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleDeviceRecovery()
        }

        let systemID = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleDeviceRecovery()
        }
        defaultInputListenerBlock = block
        AudioObjectAddPropertyListenerBlock(systemID, &address, controlQueue, block)
    }

    private func removeObservers() {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
        if let block = defaultInputListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, controlQueue, block)
            defaultInputListenerBlock = nil
        }
    }

    private func scheduleDeviceRecovery(attempt: Int = 0) {
        recoveryWorkItem?.cancel()
        let delaysMs: [Int] = [400, 250, 500, 1000, 1500, 2000]
        guard attempt < delaysMs.count else {
            diagnosticHandler?(.error("Microphone recovery failed after switching audio devices."))
            return
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            do {
                try self.configureAndStartEngine()
                let name = Self.currentDefaultInputDeviceName()
                self.diagnosticHandler?(.deviceSwitched(deviceName: name))
            } catch {
                self.scheduleDeviceRecovery(attempt: attempt + 1)
            }
        }
        recoveryWorkItem = work
        controlQueue.asyncAfter(deadline: .now() + .milliseconds(delaysMs[attempt]), execute: work)
    }

    private static func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for idx in 0..<min(srcList.count, dstList.count) {
            guard let src = srcList[idx].mData, let dst = dstList[idx].mData else { continue }
            let bytes = min(Int(srcList[idx].mDataByteSize), Int(dstList[idx].mDataByteSize))
            memcpy(dst, src, bytes)
        }
        return copy
    }

    public static func currentDefaultInputDeviceName() -> String {
        var devAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var devSize = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devAddress, 0, nil, &devSize, &deviceID) == noErr,
              deviceID != AudioObjectID(kAudioObjectUnknown) else {
            return "Default Microphone"
        }

        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, &cfName) == noErr,
              let name = cfName?.takeRetainedValue() else {
            return "Default Microphone"
        }
        return name as String
    }
}
