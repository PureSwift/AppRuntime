//
//  PNGFile.swift
//  GamePNG
//

import PNG

/// Decodes PNG files in the guest with swift-png, as swift-sprite's
/// `PNGDecoder` and swift-scene's texture loader do on a host: every color
/// type, bit depth, palette, `tRNS` and interlacing becomes straight-alpha
/// RGBA8, and an image tagged with another color space is converted to
/// sRGB. DynamicSprite and DynamicScene both read their textures with it.
///
/// It takes memory from Swift rather than libc, which a wasm guest may not
/// have.
public enum PNGFile {

    /// A decoded image: straight-alpha RGBA8, rows from the top.
    public struct Image: Equatable, Sendable {

        public var width: Int

        public var height: Int

        /// `width * 4` bytes a row.
        public var pixels: [UInt8]

        public init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }
    }

    /// Why a PNG didn't decode.
    public enum Error: Swift.Error, Equatable, Sendable {

        case invalidSignature

        case truncated

        /// The decoder's message.
        case invalidData(String)
    }

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public static func decode(_ data: [UInt8]) throws(Error) -> Image {
        guard data.count >= signature.count, Array(data[0 ..< signature.count]) == signature else {
            throw .invalidSignature
        }
        let source = Source(data)
        var image: Image?
        var failure: Diagnostic?
        withExtendedLifetime(source) {
            do throws(Diagnostic) {
                image = try read(from: source)
            } catch {
                failure = error
            }
        }
        // A short read is zero-filled to keep the decoder going; it's truncation.
        if source.overrun { throw .truncated }
        if let failure {
            throw .invalidData(failure.message.withUTF8Buffer { String(decoding: $0, as: UTF8.self) })
        }
        return image!
    }

    private static func read(from source: Source) throws(Diagnostic) -> Image {
        let host = Host(
            owner: Unmanaged.passUnretained(source).toOpaque(),
            allocate: { _, size in
                UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), 1), alignment: 16)
            },
            deallocate: { _, memory in memory?.deallocate() },
            read: { owner, destination, count in
                Unmanaged<Source>.fromOpaque(owner!).takeUnretainedValue().read(into: destination, count: Int(count))
            },
            warn: { _, _, _ in },
            warnChunk: { _, _, _, _ in }
        )
        let context = PngContext(host: host, isReading: true)
        let info = InfoStore(host: host)
        defer {
            info.release()
            context.release()
        }

        try context.readInfo(into: info)
        guard let header = info.header else { throw Diagnostic("missing IHDR") }

        // Expand palettes, low bit depths and tRNS, gray to RGB, 16-bit to 8,
        // and add opaque alpha where there's none.
        context.transformFlags.insert([.expand, .expandTransparency, .expandGrayTo8, .grayToRgb, .scale16, .addAlpha])
        context.fillerValue = 0xFFFF
        context.fillerAfterColor = true
        if header.isInterlaced {
            _ = context.enableInterlaceHandling()
        }
        try context.updateInfoForClient(info)

        let width = header.width, height = header.height
        let rowBytes = info.rowBytes
        guard rowBytes == width * 4 else { throw Diagnostic("unexpected output layout") }

        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        try pixels.withUnsafeMutableBufferPointer { buffer throws(Diagnostic) in
            var rows: [UnsafeMutablePointer<UInt8>?] = []
            rows.reserveCapacity(height)
            for row in 0 ..< height {
                rows.append(buffer.baseAddress! + row * rowBytes)
            }
            try rows.withUnsafeMutableBufferPointer { rows throws(Diagnostic) in
                try context.readImage(rows: rows.baseAddress!)
            }
            if let conversion = ColorConversion.toSRGB(from: info) {
                conversion.convert(rgba8: buffer)
            }
        }
        try context.readEnd(into: nil)
        return Image(width: width, height: height, pixels: pixels)
    }

    /// The file, served to the decoder's read callback.
    private final class Source {

        let bytes: [UInt8]

        var offset = 0

        var overrun = false

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
        }

        func read(into destination: UnsafeMutablePointer<UInt8>?, count: Int) {
            guard let destination else { return }
            let available = max(0, min(count, bytes.count - offset))
            if available > 0 {
                bytes.withUnsafeBufferPointer {
                    destination.update(from: $0.baseAddress! + offset, count: available)
                }
            }
            if available < count {
                // The callback can't throw: the decoder fails on the zeros.
                (destination + available).update(repeating: 0, count: count - available)
                overrun = true
            }
            offset += available
        }
    }
}
