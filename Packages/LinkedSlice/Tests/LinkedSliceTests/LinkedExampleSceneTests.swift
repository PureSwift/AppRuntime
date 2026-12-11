import Foundation
import Testing
import CFakeGL
import CRuntime
import DynamicFiles
import DynamicGraphics
import DynamicUI
import RuntimeABI
import RuntimeHost
import RuntimeNative

/// The example 3D scene's library (`Packages/Games`) drawing into the GL
/// that writes its calls down: its sealed macOS slice, or its `App.wasm`
/// through wasm2c and the GL shim (see `Package.swift`), which must show
/// the same scene as `ExampleSceneWasmTests` does under WasmKit. Its ship
/// comes from its bundle, baked. Part of `LinkedSliceTests`, which is
/// serialized, since both use `NativeRuntime.shared`.
extension LinkedSliceTests {

    static var linksExampleScene: Bool {
        #if LINKED_EXAMPLESCENE
        true
        #else
        false
        #endif
    }

    /// Made, with its ship baked, by `Scripts/guest.py bundle --package
    /// Packages/Games --manifest
    /// Packages/Games/Examples/ExampleScene/App.swift --target wasm32
    /// --output Packages/Games/.build/guest/bundles`.
    static var exampleSceneResources: URL {
        exampleSpritesResources
            .deletingLastPathComponent() // org.pureswift.example.sprites.app
            .deletingLastPathComponent() // bundles
            .appendingPathComponent("org.pureswift.example.scene.app/resources")
    }

    @Test(.enabled(if: linksExampleScene, "Link ExampleScene's library first; see Packages/LinkedSlice/Package.swift"))
    func exampleScene() throws {
        #if LINKED_EXAMPLESCENE
        let resources = Self.exampleSceneResources
        try #require(FileManager.default.fileExists(atPath: resources.appendingPathComponent("Scenes/ship.scene").path),
                     "Bundle the scene first: see exampleSceneResources")
        native.capabilities = nil
        RendererProxy.register(TestRenderer.self, in: native)
        RendererDelegateProxy.registerInterface(in: native)
        SurfaceProxy.register(TestSurface.self, in: native)
        SurfaceDelegateProxy.registerInterface(in: native)
        try HostFiles.configure(HostFiles.Configuration(directories: [.bundle: resources.path],
                                                        work: { $0() }, deliver: { $0() }))
        HostFilesModule.register(in: native)
        TestRenderer.last = nil
        TestSurface.last = nil
        fake_gl_reset()

        #expect(native.start(rt_main, dispatch: rt_dispatch, finalize: rt_finalize) == .ok)

        // The baked ship loaded from the bundle as the app started, so the
        // scene's view is up.
        let renderer = try #require(TestRenderer.last)
        let surface = try #require(TestSurface.last)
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
        let first = drawn()
        // SceneGL's ES 2.0 program; the ship's 16 by 16 texture, decoded
        // from the baked PNG; the ship, the floor and six crates.
        #expect(first.contains { $0.hasPrefix("glLinkProgram(") })
        #expect(first.contains("glViewport(0, 0, 640, 960)"))
        #expect(first.contains { $0.hasPrefix("glTexImage2D(") && $0.contains(", 16, 16, 0, ") }, "the ship's texture")
        #expect(first.filter { $0.hasPrefix("glDrawArrays(") || $0.hasPrefix("glDrawElements(") }.count >= 8)

        // A tap on the ship, a little above the middle of the view.
        pointer(0, x: 320, y: 440)
        pointer(2, x: 320, y: 440)
        frames(2)
        #expect(taps() == "Taps 1")

        // A tap on the front crate throws it up, with Physics3D in the
        // slice: in the air it's above the ray, and a tap meets the floor;
        // once it lands, a tap meets it again.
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
        frames(1)
        #expect(taps() == "Taps 3")

        // A lost context: the program and the texture are made again. The
        // wasm2c shim learns of it from the generation.
        surface.delegate.contextLost(surface)
        fake_gl_new_context()
        surface.delegate.contextRestored(surface)
        fake_gl_reset()
        frames(1)
        let restored = drawn()
        #expect(restored.contains { $0.hasPrefix("glLinkProgram(") })
        #expect(restored.contains { $0.hasPrefix("glTexImage2D(") && $0.contains(", 16, 16, 0, ") })
        #endif
    }
}
