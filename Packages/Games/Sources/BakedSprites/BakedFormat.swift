//
//  BakedFormat.swift
//  BakedSprites
//

/// What's wrong with a baked index file.
public enum BakedFormatError: Error, Equatable, Sendable {

    /// The file ends before what it says it holds.
    case truncated

    /// The file doesn't start with the kind's four bytes.
    case wrongMagic

    /// A version this reader doesn't know.
    case unsupportedVersion(UInt16)

    /// A name that isn't UTF-8.
    case invalidText

    /// A value out of its range: a count, a size, a filtering.
    case invalidValue

    /// Bytes after the end of what the file holds.
    case trailingBytes
}

/// Writes a baked file: little-endian numbers, and strings as a `u32`
/// byte count and their UTF-8.
public struct BakedWriter: Sendable {

    public private(set) var bytes: [UInt8] = []

    /// Starts a file with its kind's magic, the version and two reserved bytes.
    public init(magic: [UInt8], version: UInt16) {
        precondition(magic.count == 4)
        bytes = magic
        write(version)
        write(UInt16(0))
    }

    public mutating func write(_ value: UInt8) {
        bytes.append(value)
    }

    public mutating func write(_ value: UInt16) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    public mutating func write(_ value: UInt32) {
        for shift in stride(from: 0, to: 32, by: 8) {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
        }
    }

    public mutating func write(_ value: Float) {
        write(value.bitPattern)
    }

    public mutating func write(_ value: Bool) {
        write(UInt8(value ? 1 : 0))
    }

    /// A count, which must fit in a `u32`.
    public mutating func write(count: Int) {
        precondition(count >= 0 && count <= Int(UInt32.max))
        write(UInt32(count))
    }

    public mutating func write(_ value: String) {
        let utf8 = Array(value.utf8)
        write(count: utf8.count)
        bytes += utf8
    }
}

/// Reads a baked file, checking every read against the end, so a short or
/// garbled file fails rather than reading past it.
public struct BakedReader: Sendable {

    public let bytes: [UInt8]

    public private(set) var offset = 0

    /// Checks the file's magic and version.
    ///
    /// - Returns: The reader, after the header.
    public init(_ bytes: [UInt8], magic: [UInt8], version: UInt16) throws(BakedFormatError) {
        self.bytes = bytes
        guard bytes.count >= 8 else { throw .truncated }
        guard Array(bytes[0 ..< 4]) == magic else { throw .wrongMagic }
        offset = 4
        let found = try readUInt16()
        guard found == version else { throw .unsupportedVersion(found) }
        _ = try readUInt16()
    }

    /// The bytes left to read.
    public var remaining: Int { bytes.count - offset }

    public mutating func readUInt8() throws(BakedFormatError) -> UInt8 {
        guard remaining >= 1 else { throw .truncated }
        defer { offset += 1 }
        return bytes[offset]
    }

    public mutating func readUInt16() throws(BakedFormatError) -> UInt16 {
        guard remaining >= 2 else { throw .truncated }
        defer { offset += 2 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    public mutating func readUInt32() throws(BakedFormatError) -> UInt32 {
        guard remaining >= 4 else { throw .truncated }
        defer { offset += 4 }
        var value: UInt32 = 0
        for index in 0 ..< 4 {
            value |= UInt32(bytes[offset + index]) << UInt32(index * 8)
        }
        return value
    }

    /// A finite float.
    public mutating func readFloat() throws(BakedFormatError) -> Float {
        let value = Float(bitPattern: try readUInt32())
        guard value.isFinite else { throw .invalidValue }
        return value
    }

    public mutating func readBool() throws(BakedFormatError) -> Bool {
        switch try readUInt8() {
        case 0: return false
        case 1: return true
        default: throw .invalidValue
        }
    }

    /// A count of things each at least `elementSize` bytes long, which the
    /// rest of the file must have room for, so garbage can't ask for a huge
    /// array.
    public mutating func readCount(elementSize: Int) throws(BakedFormatError) -> Int {
        guard let count = Int(exactly: try readUInt32()) else { throw .truncated }
        let (needed, overflow) = count.multipliedReportingOverflow(by: max(elementSize, 1))
        guard !overflow, needed <= remaining else { throw .truncated }
        return count
    }

    public mutating func readString() throws(BakedFormatError) -> String {
        let count = try readCount(elementSize: 1)
        defer { offset += count }
        let utf8 = bytes[offset ..< offset + count]
        guard let string = String(validating: utf8, as: UTF8.self) else { throw .invalidText }
        return string
    }

    /// A `u32` that fits in an `Int`, which on wasm32 is 32 bits.
    public mutating func readInt() throws(BakedFormatError) -> Int {
        guard let value = Int(exactly: try readUInt32()) else { throw .invalidValue }
        return value
    }

    /// Checks nothing follows what was read.
    public func finish() throws(BakedFormatError) {
        guard remaining == 0 else { throw .trailingBytes }
    }
}
