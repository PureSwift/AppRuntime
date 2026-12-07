/// Whether the output is heard.
public enum AudioOutputState: Int32, Equatable, Sendable {

    /// Sound is audible.
    case running = 0

    /// Waiting for `resume()` from a user action: a browser before the
    /// first one.
    case suspended = 1

    /// The system took the output (a call, another app). The host resumes
    /// by itself afterwards.
    case interrupted = 2

    /// No output device, no `.audio` in the manifest, or a host without
    /// the contract.
    case unavailable = 3
}

/// Why a sound or a stream couldn't be had.
public enum AudioError: Int32, Error, Equatable, Sendable {

    /// No such file.
    case notFound = 1

    /// Not WAV, MP3 or another format this host decodes.
    case unsupportedFormat = 2

    /// No output device, or no capability.
    case unavailable = 3

    /// A sample rate outside 8000…48000, channels other than 1 or 2, or a
    /// path no host accepts.
    case invalidArgument = 4

    /// The task waiting for it was cancelled. Never from the host.
    case cancelled = 5
}

/// 16-bit PCM, interleaved, as `AudioStream.write` takes it.
///
/// ```swift
/// var buffer = PCMBuffer(channels: 1)
/// for n in 0..<441 {
///     buffer.append(Int16(sin(Double(n) * 0.0627) * 8000))
/// }
/// stream.write(buffer)
/// ```
public struct PCMBuffer: Equatable, Sendable {

    /// 1 or 2.
    public let channels: Int

    /// Interleaved: left, then right, for stereo.
    public var samples: [Int16]

    public init(channels: Int, samples: [Int16] = []) {
        self.channels = max(1, min(channels, 2))
        self.samples = samples
    }

    /// Whole frames: a trailing half frame isn't counted.
    public var frames: Int {
        samples.count / channels
    }

    public mutating func append(_ sample: Int16) {
        samples.append(sample)
    }

    /// The samples as little-endian bytes, whole frames only.
    public var bytes: [UInt8] {
        PCMBuffer.bytes(samples[0..<(frames * channels)])
    }

    /// Frames from `frame` on, as bytes.
    func bytes(from frame: Int) -> [UInt8] {
        PCMBuffer.bytes(samples[(frame * channels)..<(frames * channels)])
    }

    static func bytes(_ samples: ArraySlice<Int16>) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(samples.count * 2)
        for sample in samples {
            let value = UInt16(bitPattern: sample)
            bytes.append(UInt8(truncatingIfNeeded: value))
            bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        return bytes
    }
}
