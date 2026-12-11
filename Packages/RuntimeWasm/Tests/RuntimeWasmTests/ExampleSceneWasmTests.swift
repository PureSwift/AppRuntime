import Foundation
import Testing
import CFakeGL
import CRuntimeGL
import DynamicFiles
import DynamicGraphics
import DynamicUI
import RuntimeHost
import RuntimeNative
import RuntimeWasm

/// The example 3D scene as App.wasm under WasmKit: swift-scene's engine and
/// renderer in an Embedded Swift guest, its ship baked into the bundle, its
/// frames drawn through the GL shim into a GL that writes down what it's
/// asked. Part of `WasmShimTests`, which is serialized, since both use
/// `NativeRuntime.shared`.
extension WasmShimTests {

    /// Built, with its ship baked, by
    /// `Scripts/guest.py bundle --package Packages/Games --manifest
    /// Packages/Games/Examples/ExampleScene/App.swift --target wasm32
    /// --output Packages/Games/.build/guest/bundles`; skipped without it.
    static var exampleSceneBundle: URL {
        exampleSpritesBundle
            .deletingLastPathComponent()
            .appendingPathComponent("org.pureswift.example.scene.app")
    }

    static var exampleSceneURL: URL {
        exampleSceneBundle.appendingPathComponent("wasm32/App.wasm")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: WasmShimTests.exampleSceneURL.path), "Bundle the scene first: see exampleSceneBundle"))
    func exampleSceneInWasmMode() throws {
        let resources = Self.exampleSceneBundle.appendingPathComponent("resources")
        let native = NativeRuntime.shared
        native.capabilities = nil
        RendererProxy.register(WasmTestRenderer.self, in: native)
        RendererDelegateProxy.registerInterface(in: native)
        SurfaceProxy.register(WasmTestSurface.self, in: native)
        SurfaceDelegateProxy.registerInterface(in: native)
        try HostFiles.configure(HostFiles.Configuration(directories: [.bundle: resources.path],
                                                        work: { $0() }, deliver: { $0() }))
        HostFilesModule.register(in: native)
        WasmTestRenderer.last = nil
        WasmTestSurface.last = nil
        fake_gl_reset()

        let gl = WasmGL(api: Self.recordingGL())
        let bytes = Array(try Data(contentsOf: Self.exampleSceneURL))
        let app = try WasmApp(bytes: bytes, runtime: native.runtime, capabilities: [.graphics], gl: gl)
        #expect(try app.start() == .ok)

        // The baked ship loaded from the bundle as the app started, so the
        // scene's view is up.
        let renderer = try #require(WasmTestRenderer.last)
        let surface = try #require(WasmTestSurface.last)
        func taps() -> PropValue? {
            renderer.screen?.identified("taps")?.props["text"]
        }
        #expect(renderer.screen?.first { $0.type == "GLSurface" }?.props["surface"] == .int(42))
        #expect(taps() == "Taps 0")

        var timestamp: Int64 = 1_000_000_000
        func frames(_ count: Int) {
            for _ in 0 ..< count {
                surface.delegate.frame(surface, timestamp: timestamp, width: 640, height: 960)
                timestamp += 33_333_333
            }
        }
        func pointer(_ phase: Int32, x: Float, y: Float) {
            surface.delegate.pointer(surface, id: 0, kind: 0, phase: phase, x: x, y: y, buttons: phase == 2 ? 0 : 1,
                                     timestamp: timestamp)
        }
        surface.delegate.resize(surface, width: 640, height: 960, scale: 2)
        frames(1)
        let first = String(cString: fake_gl_log())
        // SceneGL's ES 2.0 program compiled and linked, through the guest's
        // own imports.
        #expect(first.contains("glCompileShader("))
        #expect(first.contains("glLinkProgram("))
        #expect(first.contains("glViewport(0, 0, 640, 960)"))
        // The ship's 16 by 16 texture, decoded in the guest from the
        // baked PNG beside ship.scene.
        #expect(first.contains(", 16, 16, 0, "), "the ship's texture")
        // The ship, the floor and six crates.
        let draws = first.components(separatedBy: "glDrawArrays(").count + first.components(separatedBy: "glDrawElements(").count - 2
        #expect(draws >= 8)

        // A tap on the ship, a little above the middle of the view: the
        // ray through it hits the ship.
        pointer(0, x: 320, y: 440)
        pointer(2, x: 320, y: 440)
        frames(2)
        #expect(taps() == "Taps 1")

        // A tap on the front crate, below the ship: Physics3D, in the guest,
        // throws it up. In the air it's above where the ray goes, so a tap
        // there meets the floor; once it lands, a tap meets it again.
        pointer(0, x: 320, y: 663)
        pointer(2, x: 320, y: 663)
        frames(8)
        #expect(taps() == "Taps 2")
        pointer(0, x: 320, y: 663)
        pointer(2, x: 320, y: 663)
        frames(1)
        #expect(taps() == "Taps 2", "the crate is in the air")
        frames(90)
        pointer(0, x: 320, y: 663)
        pointer(2, x: 320, y: 663)
        frames(1)
        #expect(taps() == "Taps 3", "the crate landed where it was")

        // A drag turns the camera, and isn't a tap.
        pointer(0, x: 100, y: 500)
        pointer(1, x: 250, y: 500)
        pointer(1, x: 400, y: 520)
        pointer(2, x: 400, y: 520)
        fake_gl_reset()
        frames(1)
        #expect(taps() == "Taps 3")
        #expect(String(cString: fake_gl_log()).contains("glUniformMatrix4fv("))

        // A lost context: the renderer is made again, and the texture
        // uploaded again from what the scene keeps.
        surface.delegate.contextLost(surface)
        gl.contextLost()
        surface.delegate.contextRestored(surface)
        fake_gl_reset()
        frames(1)
        let restored = String(cString: fake_gl_log())
        #expect(restored.contains("glLinkProgram("))
        #expect(restored.contains(", 16, 16, 0, "))
    }
}
