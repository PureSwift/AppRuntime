import Foundation
import Testing
import CFakeGL
import CRuntime
import DynamicFiles
import DynamicFonts
import DynamicGraphics
import DynamicMedia
import DynamicUI
import RuntimeABI
import RuntimeHost
import RuntimeMedia
import RuntimeNative

/// A host font with no engine behind it: each character a 6 by 8 box,
/// 8 points apart.
final class LinkedBoxFontFace: FontFace {

    static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> LinkedBoxFontFace? {
        LinkedBoxFontFace()
    }

    static func registeredNames() -> String { "" }

    func identifier() -> Int32 { 1 }

    func metrics() -> [UInt8] {
        FontRecords.encode(FontMetrics(ascent: 10, descent: 3, lineGap: 1, capHeight: 7, xHeight: 5, unitsPerEm: 1000))
    }

    func glyphs(_ characters: String) -> [UInt8] {
        FontRecords.encode(characters.unicodeScalars.map { Glyph($0.value) })
    }

    func shape(_ line: String, features: String) -> [UInt8] {
        var glyphs: [ShapedGlyph] = []
        var offset = 0
        for scalar in line.unicodeScalars {
            glyphs.append(ShapedGlyph(glyph: Glyph(scalar.value), face: 1, advance: 8, cluster: offset))
            offset += String(scalar).utf8.count
        }
        return FontRecords.encode(glyphs)
    }

    func fallback(_ identifier: Int32) -> FontFace? { nil }

    func rasterize(_ glyphs: [UInt8]) -> [UInt8] {
        let glyphs = (try? FontRecords.decodeGlyphs(glyphs)) ?? []
        return FontRecords.encode(glyphs.map { glyph in
            glyph.index == 0x20 ? .empty
                : GlyphImage(width: 6, height: 8, bearingX: 1, bearingY: 8, pixels: [UInt8](repeating: 255, count: 48))
        })
    }

    func outline(_ glyph: Int32) -> [UInt8] { [] }
}

/// The example sprite game's library (`Packages/Games`) drawing into the GL
/// that writes its calls down: its sealed macOS slice, or its `App.wasm`
/// through wasm2c and the GL shim (see `Package.swift`), which must play
/// the same game as `ExampleSpritesWasmTests` does under WasmKit. Its
/// sprites come from its bundle, baked. Part of `LinkedSliceTests`, which
/// is serialized, since both use `NativeRuntime.shared`.
extension LinkedSliceTests {

    static var linksExampleSprites: Bool {
        #if LINKED_EXAMPLESPRITES
        true
        #else
        false
        #endif
    }

    /// Made, with its sprites baked, by `Scripts/guest.py bundle --package
    /// Packages/Games --manifest
    /// Packages/Games/Examples/ExampleSprites/App.swift --target wasm32
    /// --output Packages/Games/.build/guest/bundles`.
    static var exampleSpritesResources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LinkedSliceTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LinkedSlice
            .deletingLastPathComponent() // Packages
            .appendingPathComponent("Games/.build/guest/bundles/org.pureswift.example.sprites.app/resources")
    }

    @Test(.enabled(if: linksExampleSprites, "Link ExampleSprites' library first; see Packages/LinkedSlice/Package.swift"))
    func exampleSprites() throws {
        #if LINKED_EXAMPLESPRITES
        let resources = Self.exampleSpritesResources
        try #require(FileManager.default.fileExists(atPath: resources.appendingPathComponent("Sprites").path),
                     "Bundle the game first: see exampleSpritesResources")
        native.capabilities = nil
        RendererProxy.register(TestRenderer.self, in: native)
        RendererDelegateProxy.registerInterface(in: native)
        SurfaceProxy.register(TestSurface.self, in: native)
        SurfaceDelegateProxy.registerInterface(in: native)
        try HostFiles.configure(HostFiles.Configuration(directories: [.bundle: resources.path],
                                                        work: { $0() }, deliver: { $0() }))
        HostFilesModule.register(in: native)
        FontFaceProxy.register(LinkedBoxFontFace.self, in: native)
        let platform = LinkedTestPlatform()
        HostMediaPlayback.reset()
        HostMediaPlayback.platform = platform
        HostMediaModule.register(in: native)
        defer { HostMediaPlayback.reset() }
        TestRenderer.last = nil
        TestSurface.last = nil
        fake_gl_reset()

        #expect(native.start(rt_main, dispatch: rt_dispatch, finalize: rt_finalize) == .ok)

        // The sprites loaded from the bundle as the app started, so the
        // game's view is up; nothing is drawn before a frame.
        let renderer = try #require(TestRenderer.last)
        let surface = try #require(TestSurface.last)
        func score() -> PropValue? {
            renderer.screen?.identified("score")?.props["text"]
        }
        #expect(renderer.screen?.first { $0.type == "GLSurface" }?.props["surface"] == .int(42))
        #expect(score() == "Dodged 0  Hits 0")
        #expect(drawn().isEmpty)

        // Frames 1/30 s apart, as a 30 Hz display gives them.
        var timestamp: Int64 = 1_000_000_000
        func frames(seconds: Double) {
            for _ in 0 ..< Int(seconds * 30) {
                surface.delegate.frame(surface, timestamp: timestamp, width: 640, height: 960)
                timestamp += 33_333_333
            }
        }
        surface.delegate.resize(surface, width: 640, height: 960, scale: 2)
        frames(seconds: 1 / 30)
        let first = drawn()
        // The atlas, the map's sheet and the font's atlas uploaded; the
        // shaders compiled; the scene drawn in index batches.
        #expect(first.filter { $0.hasPrefix("glTexImage2D(") }.count >= 3)
        #expect(first.contains { $0.hasPrefix("glCompileShader(") })
        #expect(first.contains { $0.hasPrefix("glDrawElements(0x0004") }, "triangles")
        #expect(first.contains("glViewport(0, 0, 640, 960)"))

        // The first rock falls on the ship where it starts: a hit, with a
        // sound from the bundle.
        frames(seconds: 2)
        #expect(score() == "Dodged 0  Hits 1")
        let sound = try #require(platform.engines.first)
        #expect(sound.source == .file(path: resources.appendingPathComponent("Sounds/hit.wav").path))

        // Held at the view's left edge, the ship lets the next rocks by.
        surface.delegate.pointer(surface, id: 0, kind: 0, phase: 0, x: 4, y: 900, buttons: 1, timestamp: timestamp)
        frames(seconds: 4)
        let dodged = try #require(score().flatMap { value -> Int? in
            guard case let .string(text) = value else { return nil }
            return Int(text.split(separator: " ")[1])
        })
        #expect(dodged >= 2)

        // Paused, the game still draws, and the score stands.
        let paused = score()
        renderer.send(try #require(renderer.screen?.button("Pause")), .tap)
        fake_gl_reset()
        frames(seconds: 0.5)
        #expect(score() == paused)
        #expect(drawn().contains { $0.hasPrefix("glDrawElements(") })

        // A lost context: the game uploads its textures again. The wasm2c
        // shim learns of it from the generation.
        renderer.send(try #require(renderer.screen?.button("Resume")), .tap)
        surface.delegate.contextLost(surface)
        fake_gl_new_context()
        surface.delegate.contextRestored(surface)
        fake_gl_reset()
        frames(seconds: 1 / 30)
        #expect(drawn().filter { $0.hasPrefix("glTexImage2D(") }.count >= 3)
        #endif
    }
}
