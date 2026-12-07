import Foundation
import Testing
import CFakeGL
import CRuntimeGL
import DynamicFiles
import DynamicFonts
import DynamicGraphics
import DynamicAudio
import DynamicUI
import RuntimeHost
import RuntimeAudio
import RuntimeNative
import RuntimeWasm

/// The example sprite game as App.wasm under WasmKit: swift-sprite's engine
/// in an Embedded Swift guest, with its sprites baked into the bundle, its
/// score in a stand-in host font, its sound through the audio host, and its frames
/// drawn through the GL shim into a GL that writes down what it's asked.
/// Part of `WasmShimTests`, which is serialized, since both use
/// `NativeRuntime.shared`.
/// An audio platform that plays nothing: it writes down what it decodes
/// and the voices it plays.
final class WasmTestAudio: AudioPlatform {

    final class Output: PlatformAudioOutput {
        let platform: WasmTestAudio
        init(_ platform: WasmTestAudio) { self.platform = platform }
        var state: AudioOutputState { .running }
        func resume() {}
        func setVolume(_ volume: Float) {}
        func setMixesWithOthers(_ mixes: Bool) {}
        func play(_ sound: any PlatformSound, volume: Float, pan: Float, rate: Float, loops: Int32,
                  finished: @escaping () -> Void) -> (any PlatformVoice)? {
            let voice = Voice(volume: volume, pan: pan, rate: rate, loops: loops)
            platform.voices.append(voice)
            return voice
        }
        func makeStream(sampleRate: Int, channels: Int, low: @escaping () -> Void) -> (any PlatformStream)? { nil }
        func close() {}
    }

    final class Sound: PlatformSound {
        let duration = 0.25
        let channels = 1
    }

    final class Voice: PlatformVoice {
        var volume: Float, pan: Float, rate: Float
        let loops: Int32
        init(volume: Float, pan: Float, rate: Float, loops: Int32) {
            self.volume = volume
            self.pan = pan
            self.rate = rate
            self.loops = loops
        }
        var isPlaying: Bool { true }
        func setPaused(_ paused: Bool) {}
        func setVolume(_ volume: Float) { self.volume = volume }
        func setPan(_ pan: Float) { self.pan = pan }
        func setRate(_ rate: Float) { self.rate = rate }
        func stop() {}
    }

    var decoded: [HostAudioSource] = []

    var voices: [Voice] = []

    func makeOutput(for output: HostAudioOutput) -> (any PlatformAudioOutput)? {
        Output(self)
    }

    func decode(_ source: HostAudioSource, streaming: Bool, completion: @escaping (Result<any PlatformSound, AudioError>) -> Void) {
        decoded.append(source)
        completion(.success(Sound()))
    }
}

/// A host font with no engine behind it: each character a 6 by 8 box,
/// 8 points apart.
final class WasmBoxFontFace: FontFace {

    static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> WasmBoxFontFace? {
        WasmBoxFontFace()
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

extension WasmShimTests {

    /// Built, with its sprites baked, by
    /// `Scripts/guest.py bundle --package Packages/Games --manifest
    /// Packages/Games/Examples/ExampleSprites/App.swift --target wasm32
    /// --output Packages/Games/.build/guest/bundles`; skipped without it.
    static var exampleSpritesBundle: URL {
        exampleUIURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Packages/Games/.build/guest/bundles/org.pureswift.example.sprites.app")
    }

    static var exampleSpritesURL: URL {
        exampleSpritesBundle.appendingPathComponent("wasm32/App.wasm")
    }

    /// Every GL function, from the fake GL.
    static func recordingGL() -> rt_gl_api {
        var api = rt_gl_api()
        let missing = rt_gl_api_load(&api, { name, _ in fake_gl_function(name) }, nil)
        precondition(missing == 0, "the fake GL defines every function")
        return api
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: WasmShimTests.exampleSpritesURL.path), "Bundle the game first: see exampleSpritesBundle"))
    func exampleSpritesInWasmMode() throws {
        let resources = Self.exampleSpritesBundle.appendingPathComponent("resources")
        let native = NativeRuntime.shared
        native.capabilities = nil
        RendererProxy.register(WasmTestRenderer.self, in: native)
        RendererDelegateProxy.registerInterface(in: native)
        SurfaceProxy.register(WasmTestSurface.self, in: native)
        SurfaceDelegateProxy.registerInterface(in: native)
        try HostFiles.configure(HostFiles.Configuration(directories: [.bundle: resources.path],
                                                        work: { $0() }, deliver: { $0() }))
        HostFilesModule.register(in: native)
        FontFaceProxy.register(WasmBoxFontFace.self, in: native)
        let platform = WasmTestAudio()
        HostAudioOutput.reset()
        HostAudioOutput.platform = platform
        HostAudioOutput.work = { $0() }
        HostAudioOutput.deliver = { $0() }
        HostAudioModule.register(in: native)
        defer { HostAudioOutput.reset() }
        WasmTestRenderer.last = nil
        WasmTestSurface.last = nil
        fake_gl_reset()

        let gl = WasmGL(api: Self.recordingGL())
        let bytes = Array(try Data(contentsOf: Self.exampleSpritesURL))
        let app = try WasmApp(bytes: bytes, runtime: native.runtime, capabilities: [.graphics, .audio], gl: gl)
        let contracts = try #require(WasmApp.contracts(of: app.module))
        #expect(contracts.first { $0.name == "org.pureswift.graphics.Surface" }?.capability == .graphics)
        #expect(try app.start() == .ok)

        // The sprites loaded from the bundle as the app started, so the
        // game's view is up; nothing is drawn before a frame.
        let renderer = try #require(WasmTestRenderer.last)
        let surface = try #require(WasmTestSurface.last)
        func score() -> PropValue? {
            renderer.screen?.identified("score")?.props["text"]
        }
        #expect(renderer.screen?.first { $0.type == "GLSurface" }?.props["surface"] == .int(42))
        #expect(score() == "Dodged 0  Hits 0")
        #expect(renderer.screen?.button("Pause") != nil)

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
        let first = String(cString: fake_gl_log())
        // The atlas, the map's sheet and the font's atlas uploaded; the
        // shaders compiled; the scene drawn in index batches.
        #expect(first.components(separatedBy: "glTexImage2D(").count - 1 >= 3)
        #expect(!first.contains(", 80, 28, 0, "), "nothing is in the pixel font yet")
        #expect(first.contains("glCompileShader("))
        #expect(first.contains("glDrawElements(0x0004"), "triangles")
        #expect(first.contains("glViewport(0, 0, 640, 960)"))

        // The first rock falls on the ship where it starts: a hit, with a
        // sound from the bundle, loaded once and played once, panned by
        // where it hit in the view.
        frames(seconds: 2)
        #expect(score() == "Dodged 0  Hits 1")
        #expect(platform.decoded == [.file(path: resources.appendingPathComponent("Sounds/hit.wav").path)])
        let hit = try #require(platform.voices.first)
        #expect(platform.voices.count == 1)
        #expect((-1 ... 1).contains(hit.pan) && hit.loops == 0 && hit.rate == 1)

        // Held at the view's left edge, the ship lets the next rocks by.
        surface.delegate.pointer(surface, id: 0, kind: 0, phase: 0, x: 4, y: 900, buttons: 1, timestamp: timestamp)
        frames(seconds: 4)
        let dodged = try #require(score().flatMap { value -> Int? in
            guard case let .string(text) = value else { return nil }
            return Int(text.split(separator: " ")[1])
        })
        #expect(dodged >= 2)

        // Paused, the game still draws, the score stands, and "PAUSED" is
        // drawn in the baked pixel font: its 80 by 28 page is uploaded.
        let paused = score()
        renderer.send(try #require(renderer.screen?.button("Pause")), .tap)
        fake_gl_reset()
        frames(seconds: 0.5)
        #expect(score() == paused)
        let pausedLog = String(cString: fake_gl_log())
        #expect(pausedLog.contains("glDrawElements("))
        #expect(pausedLog.contains(", 80, 28, 0, "), "the pixel font's page")

        // A lost context: the game uploads its textures again.
        renderer.send(try #require(renderer.screen?.button("Resume")), .tap)
        surface.delegate.contextLost(surface)
        gl.contextLost()
        surface.delegate.contextRestored(surface)
        fake_gl_reset()
        frames(seconds: 1 / 30)
        #expect(String(cString: fake_gl_log()).components(separatedBy: "glTexImage2D(").count - 1 >= 3)
    }
}
