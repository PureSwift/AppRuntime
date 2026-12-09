import Testing
import CFakeGL
import DynamicGraphics
import FakeGLAccess
@testable import DynamicScene

/// GL's calls since the last reset, one a line.
func glCalls() -> [String] {
    String(cString: fake_gl_log()).split(separator: "\n").map(String.init)
}

func glCalls(_ prefix: String) -> [String] {
    glCalls().filter { $0.hasPrefix(prefix + "(") }
}

/// Draws of either kind.
func glDraws() -> Int {
    glCalls("glDrawArrays").count + glCalls("glDrawElements").count
}

/// Frames drawn through the fake GL, one test at a time: its log is global.
@Suite(.serialized, .fakeGL) struct SceneDrawingTests {

    static func frame(at milliseconds: Int64, width: Int32 = 64, height: Int32 = 32) -> SurfaceFrame {
        SurfaceFrame(timestamp: milliseconds * 1_000_000, width: width, height: height)
    }

    @Test func everyFunctionIsTheGuestsImport() {
        for name in ["glActiveTexture", "glBufferData", "glDrawElements", "glGetString", "glUniformMatrix4fv", "glViewport"] {
            #expect(GLES2SceneBackend.function(named: name) == UnsafeRawPointer(fake_gl_function(name)), "\(name)")
            #expect(GLES2SceneBackend.function(named: name) != nil)
        }
        // OpenGL 3.3's, which ES 2.0 hasn't.
        #expect(GLES2SceneBackend.function(named: "glGenVertexArrays") == nil)
        #expect(GLES2SceneBackend.function(named: "glViewpor") == nil)
        #expect(GLES2SceneBackend.function(named: "") == nil)
    }

    @Test func drawingNeedsASurfacesFrame() {
        let backend = GLES2SceneBackend(assets: SceneAssets())
        #expect(throws: RenderError.targetUnavailable) {
            _ = try backend.beginFrame(target: RenderTargetDescriptor(width: 1, height: 1))
        }
        #expect(backend.renderer == nil)
    }

    @Test func aFrameDrawsTheScene() throws {
        let scene = shipScene()
        scene.background = .color([1, 0, 0, 1])
        let assets = SceneAssets()
        assets.add(try shipFiles())
        let driver = SceneSurfaceDriver(scene: scene, backend: GLES2SceneBackend(assets: assets))
        fake_gl_reset()
        driver.draw(Self.frame(at: 0))
        #expect(driver.backend.failure == nil)
        #expect(driver.backend.renderer?.dialect == .openGLES20)
        #expect(glCalls("glViewport") == ["glViewport(0, 0, 64, 32)"])
        // The background, which is 1 in any gamma.
        #expect(glCalls("glClearColor") == ["glClearColor(1, 0, 0, 1)"])
        #expect(glCalls("glCreateProgram").count == 1)
        // A draw for each of the box's faces, which are its submeshes.
        #expect(glDraws() == 6)
        // The box's texture, read from the assets: 2 by 1.
        #expect(glCalls("glTexImage2D").contains { $0.contains(", 2, 1, 0,") })
        #expect(!driver.backend.isDrawing)
    }

    @Test func theRendererIsKeptUntilTheContextIsLost() {
        let driver = SceneSurfaceDriver(scene: shipScene(), backend: GLES2SceneBackend(assets: SceneAssets()))
        driver.draw(Self.frame(at: 0))
        let renderer = driver.backend.renderer
        fake_gl_reset()
        driver.draw(Self.frame(at: 16))
        #expect(driver.backend.renderer === renderer)
        #expect(glCalls("glCreateProgram").isEmpty)
        driver.events.contextLost(TestSurface())
        #expect(driver.backend.renderer == nil)
        driver.draw(Self.frame(at: 32))
        #expect(driver.backend.renderer != nil && driver.backend.renderer !== renderer)
        #expect(glCalls("glCreateProgram").count == 1)
        // The box's buffers are made again.
        #expect(!glCalls("glBufferData").isEmpty)
    }

    @Test func framesMoveTheSceneByTheTimeBetweenThemAtMostATenth() {
        let scene = shipScene()
        let driver = SceneSurfaceDriver(scene: scene, backend: GLES2SceneBackend(assets: SceneAssets()))
        driver.draw(Self.frame(at: 1000))
        #expect(scene.time == .zero)
        driver.draw(Self.frame(at: 1016))
        #expect(scene.time == .milliseconds(16))
        driver.draw(Self.frame(at: 5000))
        #expect(scene.time == .milliseconds(116))
        // Off the screen and back: the next frame moves it by nothing.
        driver.stop()
        driver.draw(Self.frame(at: 9000))
        #expect(scene.time == .milliseconds(116))
    }

    @Test func aPausedSceneIsDrawnWithoutMoving() {
        let scene = shipScene()
        scene.isPaused = true
        let driver = SceneSurfaceDriver(scene: scene, backend: GLES2SceneBackend(assets: SceneAssets()))
        driver.draw(Self.frame(at: 0))
        fake_gl_reset()
        driver.draw(Self.frame(at: 16))
        #expect(scene.time == .zero)
        #expect(glDraws() == 6)
    }

    @Test func anotherSceneReplacesTheFirst() {
        let first = shipScene(), second = Scene()
        let driver = SceneSurfaceDriver(scene: first, backend: GLES2SceneBackend(assets: SceneAssets()))
        driver.draw(Self.frame(at: 0))
        driver.draw(Self.frame(at: 16))
        driver.scene = second
        #expect(driver.renderer.scene === second)
        fake_gl_reset()
        driver.draw(Self.frame(at: 32))
        #expect(second.time == .zero)
        #expect(glDraws() == 0)
    }

    @Test func defaultLightingIsAnOption() {
        let driver = SceneSurfaceDriver(scene: shipScene(), backend: GLES2SceneBackend(assets: SceneAssets()))
        driver.draw(Self.frame(at: 0))
        #expect(!driver.renderer.autoenablesDefaultLighting)
        driver.options = .autoenablesDefaultLighting
        driver.draw(Self.frame(at: 16))
        #expect(driver.renderer.autoenablesDefaultLighting)
    }
}

/// A host's surface, which the tests send events through.
final class TestSurface: Surface {

    static func make(_ delegate: any SurfaceDelegate) -> TestSurface { TestSurface() }

    func identifier() -> Int32 { 1 }

    func setPointerCaptured(_ captured: Bool) -> Bool { false }
}
