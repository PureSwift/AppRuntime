//
//  PNGImage.swift
//  DynamicSprite
//

import GamePNG
import SpriteCore

/// Decodes PNG files in the guest into a `PixelBuffer`, with `GamePNG`'s
/// decoder: every color type, bit depth, palette, `tRNS` and interlacing
/// becomes straight-alpha RGBA8, and an image tagged with another color
/// space is converted to sRGB.
public enum PNGImage {

    /// Why a PNG didn't decode.
    public typealias Error = PNGFile.Error

    public static func decode(_ data: [UInt8]) throws(Error) -> PixelBuffer {
        let image = try PNGFile.decode(data)
        return PixelBuffer(width: image.width, height: image.height, pixels: image.pixels)
    }
}
