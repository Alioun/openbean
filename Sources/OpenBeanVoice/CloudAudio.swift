// SPDX-License-Identifier: Apache-2.0

#if os(macOS)
import AudioToolbox
import Foundation
import OpenBeanKit

/// Keep one window of mono PCM in memory. The encoded file's duration is only an estimate.
final class CloudAudio {
    private static let rate = 16_000
    private let file: ExtAudioFileRef
    private var samples: [Int16] = []
    private var consumed = 0
    private var atEnd = false
    let estimatedDuration: Double
    var position: Double { Double(consumed) / Double(Self.rate) }

    static func isRecording(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        // The first Ogg page of an OpenBean recording carries the Opus identification packet.
        guard let header = try? file.read(upToCount: 48), header.count == 48 else { return false }
        return header.starts(with: "OggS".utf8) && header[28..<36].elementsEqual("OpusHead".utf8)
    }

    init(_ url: URL) throws {
        var handle: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(url as CFURL, &handle) == noErr, let handle else {
            throw CloudTranscriptionError.invalidAudio
        }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        var length: Int64 = 0
        var lengthSize = UInt32(MemoryLayout.size(ofValue: length))
        guard ExtAudioFileGetProperty(handle, kExtAudioFileProperty_FileDataFormat, &size, &format) == noErr,
              format.mSampleRate > 0,
              ExtAudioFileGetProperty(handle, kExtAudioFileProperty_FileLengthFrames, &lengthSize, &length) == noErr else {
            ExtAudioFileDispose(handle)
            throw CloudTranscriptionError.invalidAudio
        }
        estimatedDuration = max(1, Double(length) / format.mSampleRate)
        var pcm = AudioStreamBasicDescription(mSampleRate: Double(Self.rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
            mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        guard ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat, size, &pcm) == noErr else {
            ExtAudioFileDispose(handle)
            throw CloudTranscriptionError.invalidAudio
        }
        file = handle
    }

    deinit { ExtAudioFileDispose(file) }

    struct Slice: Sendable {
        let window: ClosedRange<Double>
        let samples: ArraySlice<Int16>

        var wave: Data { CloudAudio.wav(samples) }

        func excerpt(start: Double, end: Double) -> Data {
            let first = max(0, Int(((start - window.lowerBound) * Double(rate)).rounded()))
            let last = min(samples.count, Int(((end - window.lowerBound) * Double(rate)).rounded()))
            return CloudAudio.wav(samples[first..<last])
        }
    }

    /// Samples already handed out. A resumed request starts at the end of its last saved section.
    var sample: Int { consumed }

    /// Skip audio that earlier sections already covered. A shorter file means the recording changed.
    func skip(to target: Int) throws {
        while consumed < target {
            try fill(Self.rate * 30)
            guard !samples.isEmpty else { throw CloudDraftError.changed }
            let count = min(samples.count, target - consumed)
            samples.removeFirst(count)
            consumed += count
        }
    }

    private func fill(_ wanted: Int) throws {
        var buffer = [Int16](repeating: 0, count: Self.rate)
        while samples.count < wanted && !atEnd {
            try Task.checkCancellation()
            var frames = UInt32(buffer.count)
            let status = buffer.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1,
                    mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                return ExtAudioFileRead(file, &frames, &list)
            }
            // Ogg Opus can signal EOF with eofErr instead of a zero-length read.
            if status == -39 {
                atEnd = true
                break
            }
            guard status == noErr else { throw CloudTranscriptionError.invalidAudio }
            atEnd = frames == 0
            samples.append(contentsOf: buffer.prefix(Int(frames)))
        }
    }

    func nextSlice(targetSeconds: Int, endingBy boundary: Double? = nil) throws -> Slice? {
        let rate = Self.rate
        try fill((targetSeconds + 5) * rate)
        guard !samples.isEmpty else { return nil }
        var count = Self.cut(samples, targetSeconds: targetSeconds)
        if let boundary, boundary > position, boundary < position + Double(count) / Double(rate) {
            count = max(1, Int(((boundary - position) * Double(rate)).rounded()))
        }
        let start = position
        let pcm = samples.prefix(count)
        samples = Array(samples.dropFirst(count))
        consumed += count
        return Slice(window: start...position, samples: pcm)
    }

    private static func wav(_ samples: ArraySlice<Int16>) -> Data {
        let bytes = UInt32(samples.count * 2)
        var wave = Data("RIFF".utf8)
        wave += u32le(36 + bytes)
        wave += Data("WAVEfmt ".utf8)
        wave += u32le(16) + u16le(1) + u16le(1)
        wave += u32le(UInt32(rate)) + u32le(UInt32(rate * 2)) + u16le(2) + u16le(16)
        wave += Data("data".utf8)
        wave += u32le(bytes)
        samples.withUnsafeBytes { wave.append(contentsOf: $0) }
        return wave
    }

    /// Prefer the quietest 200 ms in the last ten seconds. Leave five seconds for the next slice.
    static func cut(_ samples: [Int16], targetSeconds: Int = 30) -> Int {
        guard samples.count >= (targetSeconds + 5) * rate else { return samples.count }
        let width = rate / 5
        var best = targetSeconds * rate
        var lowest = Int.max
        for center in stride(from: best, through: best - 10 * rate, by: -width) {
            let start = center - width / 2
            let energy = samples[start..<(start + width)].reduce(0) { $0 + abs(Int($1)) }
            if energy < lowest {
                lowest = energy
                best = center
            }
        }
        return best
    }
}
#endif
