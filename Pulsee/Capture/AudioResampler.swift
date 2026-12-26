import Accelerate
import AVFoundation
import CoreMedia
import Foundation
import os.lock

// MARK: - Real-Time Lock-Free-Style Ring Buffer (IOProc Safe)

/// Pre-allocated Float32 ring buffer suitable for Core Audio IOProc callbacks.
/// `write` uses `os_unfair_lock_trylock` with zero heap allocations so the real-time
/// audio thread never blocks, logs, or allocates.
public final class RealTimeAudioRingBuffer: @unchecked Sendable {
    private let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private var writeIndex: Int = 0
    private var readIndex: Int = 0
    private var count: Int = 0
    private var lock = os_unfair_lock_s()
    private var droppedFramesStorage: Int64 = 0

    public init(capacity: Int) {
        let safeCap = max(1024, capacity)
        self.capacity = safeCap
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: safeCap)
        self.storage.initialize(repeating: 0, count: safeCap)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    public var droppedFrames: Int64 {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return droppedFramesStorage
    }

    public var availableFrames: Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return count
    }

    /// Non-blocking write intended for real-time audio callbacks.
    /// Overwrites oldest samples if full or skips if lock is briefly contended.
    @discardableResult
    public func write(from pointer: UnsafePointer<Float>, count frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        guard os_unfair_lock_trylock(&lock) else {
            return 0
        }
        defer { os_unfair_lock_unlock(&lock) }

        var src = pointer
        var remaining = frameCount

        // If incoming write exceeds total capacity, keep only the newest `capacity` samples.
        if remaining > capacity {
            let skip = remaining - capacity
            src = src.advanced(by: skip)
            remaining = capacity
            droppedFramesStorage += Int64(skip)
        }

        let freeSpace = capacity - count
        if remaining > freeSpace {
            let overflow = remaining - freeSpace
            readIndex = (readIndex + overflow) % capacity
            count -= overflow
            droppedFramesStorage += Int64(overflow)
        }

        let firstChunk = min(remaining, capacity - writeIndex)
        storage.advanced(by: writeIndex).update(from: src, count: firstChunk)
        let secondChunk = remaining - firstChunk
        if secondChunk > 0 {
            storage.update(from: src.advanced(by: firstChunk), count: secondChunk)
        }

        writeIndex = (writeIndex + remaining) % capacity
        count += remaining
        return remaining
    }

    /// Reads up to `maxFrames` into a destination array. Safe for background drain queues.
    public func read(maxFrames: Int) -> [Float] {
        guard maxFrames > 0 else { return [] }
        os_unfair_lock_lock(&lock)
        let toRead = min(maxFrames, count)
        if toRead == 0 {
            os_unfair_lock_unlock(&lock)
            return []
        }

        var output = [Float](repeating: 0, count: toRead)
        output.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            let firstChunk = min(toRead, capacity - readIndex)
            base.update(from: storage.advanced(by: readIndex), count: firstChunk)
            let secondChunk = toRead - firstChunk
            if secondChunk > 0 {
                base.advanced(by: firstChunk).update(from: storage, count: secondChunk)
            }
        }

        readIndex = (readIndex + toRead) % capacity
        count -= toRead
        os_unfair_lock_unlock(&lock)
        return output
    }

    public func reset() {
        os_unfair_lock_lock(&lock)
        writeIndex = 0
        readIndex = 0
        count = 0
        droppedFramesStorage = 0
        os_unfair_lock_unlock(&lock)
    }
}

// MARK: - 16 kHz Float32 Mono Resampler

public final class AudioResampler: @unchecked Sendable {
    public static let targetSampleRate: Double = 16_000.0
    public static let targetFormat: AVAudioFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: targetSampleRate,
        channels: 1,
        interleaved: false
    )!

    private var converter: AVAudioConverter?
    private var currentInputFormat: AVAudioFormat?

    public init() {}

    public func reset() {
        converter = nil
        currentInputFormat = nil
    }

    public func convert(_ inputBuffer: AVAudioPCMBuffer) -> [Float] {
        let frameLength = inputBuffer.frameLength
        guard frameLength > 0 else { return [] }

        let inputFormat = inputBuffer.format

        // Fast path: already 16 kHz Float32 mono.
        if inputFormat.sampleRate == Self.targetSampleRate,
           inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32,
           let channelData = inputFormat.isInterleaved ? nil : inputBuffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channelData, count: Int(frameLength)))
        }

        if currentInputFormat == nil || !formatsMatch(currentInputFormat!, inputFormat) {
            converter = AVAudioConverter(from: inputFormat, to: Self.targetFormat)
            converter?.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            currentInputFormat = inputFormat
        }

        guard let converter else {
            return fallbackDownmixAndResample(inputBuffer)
        }

        let ratio = Self.targetSampleRate / max(1.0, inputFormat.sampleRate)
        let outputCapacity = AVAudioFrameCount(ceil(Double(frameLength) * ratio)) + 32
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: Self.targetFormat,
            frameCapacity: outputCapacity
        ) else {
            return []
        }

        var error: NSError?
        var supplied = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        let status = converter.convert(to: outputBuffer, error: &error, withInputFrom: inputBlock)
        guard status != .error, error == nil, outputBuffer.frameLength > 0,
              let floatData = outputBuffer.floatChannelData?[0] else {
            return []
        }

        return Array(UnsafeBufferPointer(start: floatData, count: Int(outputBuffer.frameLength)))
    }

    public func convertMonoSamples(_ samples: [Float], sourceSampleRate: Double) -> [Float] {
        guard !samples.isEmpty else { return [] }
        if abs(sourceSampleRate - Self.targetSampleRate) < 1.0 {
            return samples
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: max(8_000.0, sourceSampleRate),
            channels: 1,
            interleaved: false
        ),
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return []
        }
        pcm.frameLength = AVAudioFrameCount(samples.count)
        if let channel = pcm.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    channel.update(from: base, count: samples.count)
                }
            }
        }
        return convert(pcm)
    }

    public static func rmsLevel(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var rms: Float = 0
        samples.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(samples.count))
        }
        return rms
    }

    public static func normalizedLevel(rms: Float) -> Float {
        // Maps -60 dBFS..0 dBFS to 0.0..1.0 for UI meters.
        guard rms > 0 else { return 0 }
        let db = 20.0 * log10f(max(rms, 1e-6))
        return max(0.0, min(1.0, (db + 60.0) / 60.0))
    }

    private func formatsMatch(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        abs(lhs.sampleRate - rhs.sampleRate) < 0.5 &&
            lhs.channelCount == rhs.channelCount &&
            lhs.commonFormat == rhs.commonFormat &&
            lhs.isInterleaved == rhs.isInterleaved
    }

    private func fallbackDownmixAndResample(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let channels = buffer.floatChannelData else { return [] }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return [] }

        var mono = [Float](repeating: 0, count: frameCount)
        let invChannels = 1.0 / Float(channelCount)
        for ch in 0..<channelCount {
            let ptr = channels[ch]
            for i in 0..<frameCount {
                mono[i] += ptr[i] * invChannels
            }
        }

        let ratio = Self.targetSampleRate / max(1.0, buffer.format.sampleRate)
        let outCount = max(1, Int(Double(frameCount) * ratio))
        var resampled = [Float](repeating: 0, count: outCount)
        for i in 0..<outCount {
            let srcPos = min(Double(frameCount - 1), Double(i) / ratio)
            let idx = Int(srcPos)
            let frac = Float(srcPos - Double(idx))
            let nextIdx = min(frameCount - 1, idx + 1)
            resampled[i] = mono[idx] * (1.0 - frac) + mono[nextIdx] * frac
        }
        return resampled
    }
}

// MARK: - 5–10 Second Chunk Accumulator with Energy VAD

public final class AudioChunkAccumulator: @unchecked Sendable {
    public let speaker: Speaker
    public let sampleRate: Int = 16_000
    public let minChunkSamples: Int
    public let targetChunkSamples: Int
    public let maxChunkSamples: Int
    public let pauseSplitSamples: Int
    public let silenceThresholdRMS: Float

    private var buffer: [Float] = []
    private var chunkStartedAt: Date?
    private var trailingSilenceSamples: Int = 0
    private var hadSpeechInChunk: Bool = false

    public init(
        speaker: Speaker,
        minSeconds: Double = 5.0,
        targetSeconds: Double = 8.0,
        maxSeconds: Double = 10.0,
        pauseSplitSeconds: Double = 1.2,
        silenceThresholdDB: Float = -52.0
    ) {
        self.speaker = speaker
        self.minChunkSamples = Int(minSeconds * 16_000.0)
        self.targetChunkSamples = Int(targetSeconds * 16_000.0)
        self.maxChunkSamples = Int(maxSeconds * 16_000.0)
        self.pauseSplitSamples = Int(pauseSplitSeconds * 16_000.0)
        self.silenceThresholdRMS = powf(10.0, silenceThresholdDB / 20.0)
        self.buffer.reserveCapacity(self.maxChunkSamples + 16_000)
    }

    /// Appends 16 kHz Float32 mono samples and returns zero or more ready chunks.
    public func append(samples: [Float], timestamp: Date = Date()) -> [AudioChunk] {
        guard !samples.isEmpty else { return [] }

        let rms = AudioResampler.rmsLevel(of: samples)
        let isSpeech = rms >= silenceThresholdRMS

        if buffer.isEmpty {
            let chunkDuration = Double(samples.count) / Double(sampleRate)
            chunkStartedAt = timestamp.addingTimeInterval(-chunkDuration)
        }

        buffer.append(contentsOf: samples)

        if isSpeech {
            hadSpeechInChunk = true
            trailingSilenceSamples = 0
        } else {
            trailingSilenceSamples += samples.count
        }

        var emitted: [AudioChunk] = []

        while buffer.count >= maxChunkSamples {
            let slice = Array(buffer.prefix(maxChunkSamples))
            buffer.removeFirst(maxChunkSamples)
            if let chunk = finalizeChunk(samples: slice, endedAt: timestamp, hadSpeech: hadSpeechInChunk) {
                emitted.append(chunk)
            }
            let remainingDuration = Double(buffer.count) / Double(sampleRate)
            chunkStartedAt = timestamp.addingTimeInterval(-remainingDuration)
            hadSpeechInChunk = AudioResampler.rmsLevel(of: buffer) >= silenceThresholdRMS
            trailingSilenceSamples = hadSpeechInChunk ? 0 : buffer.count
        }

        // Natural pause split between 5s and 10s so sentences aren't sliced mid-word.
        let readyForPauseSplit = buffer.count >= minChunkSamples && trailingSilenceSamples >= pauseSplitSamples
        let readyAtTarget = buffer.count >= targetChunkSamples && trailingSilenceSamples >= (pauseSplitSamples / 2)

        if readyForPauseSplit || readyAtTarget {
            let slice = buffer
            let speechFlag = hadSpeechInChunk
            buffer.removeAll(keepingCapacity: true)
            trailingSilenceSamples = 0
            hadSpeechInChunk = false
            chunkStartedAt = nil
            if let chunk = finalizeChunk(samples: slice, endedAt: timestamp, hadSpeech: speechFlag) {
                emitted.append(chunk)
            }
        }

        return emitted
    }

    /// Flushes remaining buffered speech (>= 0.8s) when capture stops.
    public func flush(timestamp: Date = Date()) -> AudioChunk? {
        let minFlushSamples = Int(0.8 * Double(sampleRate))
        defer {
            buffer.removeAll(keepingCapacity: false)
            chunkStartedAt = nil
            trailingSilenceSamples = 0
            hadSpeechInChunk = false
        }
        guard buffer.count >= minFlushSamples, hadSpeechInChunk else {
            return nil
        }
        return finalizeChunk(samples: buffer, endedAt: timestamp, hadSpeech: true)
    }

    public func reset() {
        buffer.removeAll(keepingCapacity: false)
        chunkStartedAt = nil
        trailingSilenceSamples = 0
        hadSpeechInChunk = false
    }

    private func finalizeChunk(samples: [Float], endedAt: Date, hadSpeech: Bool) -> AudioChunk? {
        let rms = AudioResampler.rmsLevel(of: samples)
        guard hadSpeech || rms >= silenceThresholdRMS else {
            // Skip pure silence to save CPU/GPU and prevent Whisper hallucinations.
            return nil
        }
        let duration = Double(samples.count) / Double(sampleRate)
        let startedAt = chunkStartedAt ?? endedAt.addingTimeInterval(-duration)
        return AudioChunk(
            speaker: speaker,
            samples: samples,
            startedAt: startedAt,
            endedAt: endedAt,
            rmsLevel: rms
        )
    }
}

// MARK: - CMSampleBuffer Audio Extraction Helper

public enum SampleBufferAudioConverter {
    /// Converts a Core Media audio `CMSampleBuffer` (used by ScreenCaptureKit) to an `AVAudioPCMBuffer`.
    /// Performs the two-step `CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer` call to handle
    /// non-interleaved multi-buffer stereo safely.
    public static func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return nil
        }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0 else { return nil }

        var requiredSize: Int = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &requiredSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, requiredSize > 0 else { return nil }

        let rawList = UnsafeMutableRawPointer.allocate(
            byteCount: requiredSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawList.deallocate() }
        let bufferListPtr = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let fillStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: bufferListPtr,
            bufferListSize: requiredSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard fillStatus == noErr else { return nil }
        _ = blockBuffer // Keep retained until sample copy completes.

        var asbd = streamDescPtr.pointee
        guard let format = AVAudioFormat(streamDescription: &asbd),
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(numSamples)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(numSamples)

        let buffers = UnsafeMutableAudioBufferListPointer(bufferListPtr)
        let isInterleaved = format.isInterleaved

        if format.commonFormat == .pcmFormatFloat32 {
            if isInterleaved, let dst = pcmBuffer.mutableAudioBufferList.pointee.mBuffers.mData,
               let first = buffers.first, let src = first.mData {
                let bytes = min(Int(first.mDataByteSize), Int(pcmBuffer.mutableAudioBufferList.pointee.mBuffers.mDataByteSize))
                memcpy(dst, src, bytes)
            } else if let floatChannels = pcmBuffer.floatChannelData {
                for ch in 0..<min(Int(format.channelCount), buffers.count) {
                    guard let src = buffers[ch].mData else { continue }
                    let copyCount = min(numSamples, Int(buffers[ch].mDataByteSize) / MemoryLayout<Float>.size)
                    floatChannels[ch].update(from: src.assumingMemoryBound(to: Float.self), count: copyCount)
                }
            }
        } else {
            let dstList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
            for idx in 0..<min(buffers.count, dstList.count) {
                guard let src = buffers[idx].mData, let dst = dstList[idx].mData else { continue }
                let bytes = min(Int(buffers[idx].mDataByteSize), Int(dstList[idx].mDataByteSize))
                memcpy(dst, src, bytes)
            }
        }

        return pcmBuffer
    }
}
