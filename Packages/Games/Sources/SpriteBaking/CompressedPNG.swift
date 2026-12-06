//
//  CompressedPNG.swift
//  SpriteBaking
//

import PNG
import SpriteCore

/// Writes RGBA8 PNGs with swift-png, compressed: swift-sprite's
/// `PNGEncoder` stores its blocks uncompressed, which would make an app's
/// bundle several times bigger.
enum CompressedPNG {

    struct Failure: Error, CustomStringConvertible {

        let description: String
    }

    static func encode(_ image: PixelBuffer) throws -> [UInt8] {
        let spool = Spool()
        do throws(Diagnostic) {
            try withExtendedLifetime(spool) { () throws(Diagnostic) in
                try write(image, to: spool)
            }
        } catch {
            throw Failure(description: error.message.withUTF8Buffer { String(decoding: $0, as: UTF8.self) })
        }
        return spool.bytes
    }

    private static func write(_ image: PixelBuffer, to spool: Spool) throws(Diagnostic) {
        let host = Host(
            owner: Unmanaged.passUnretained(spool).toOpaque(),
            allocate: { _, size in
                UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), 1), alignment: 16)
            },
            deallocate: { _, memory in memory?.deallocate() },
            read: { _, _, _ in },
            warn: { _, _, _ in },
            warnChunk: { _, _, _, _ in },
            writeBytes: { owner, data, count in
                guard let data else { return }
                Unmanaged<Spool>.fromOpaque(owner!).takeUnretainedValue().bytes
                    .append(contentsOf: UnsafeBufferPointer(start: data, count: Int(count)))
            },
            flushBytes: { _ in }
        )
        let writer = PngContext(host: host, isReading: false)
        let info = InfoStore(host: host)
        defer {
            info.release()
            writer.release()
        }
        try writer.writeHeader(Header.Fields(
            width: UInt32(image.width),
            height: UInt32(image.height),
            bitDepth: 8,
            // RGBA.
            colorType: 6,
            compressionMethod: 0,
            filterMethod: 0,
            interlaceMethod: 0
        ))
        try writer.writePalette(info)
        try image.pixels.withUnsafeBufferPointer { pixels throws(Diagnostic) in
            for row in 0 ..< image.height {
                try writer.writeRow(pixels.baseAddress! + row * image.width * 4)
            }
        }
        try writer.writeEnd(info)
    }

    private final class Spool {

        var bytes: [UInt8] = []
    }
}
