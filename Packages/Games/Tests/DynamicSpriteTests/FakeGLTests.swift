import Testing
import CFakeGL
import FakeGLAccess
import DynamicGraphics
import SpriteCore
import SpriteGraph
@testable import DynamicSprite

/// GL's calls since the last reset, one a line.
func glCalls() -> [String] {
    String(cString: fake_gl_log()).split(separator: "\n").map(String.init)
}

func glCalls(_ prefix: String) -> [String] {
    glCalls().filter { $0.hasPrefix(prefix + "(") }
}

/// A host's surface, which the tests send frames and input through.
final class TestSurface: Surface {

    static func make(_ delegate: any SurfaceDelegate) -> TestSurface { TestSurface() }

    func identifier() -> Int32 { 1 }

    func setPointerCaptured(_ captured: Bool) -> Bool { false }
}

/// Everything that draws through the fake GL, one test at a time: its log
/// is global, and DynamicScene's tests draw through it too.
@Suite(.serialized, .fakeGL) struct FakeGLTests {

    /// A frame of one quad, textured with `texture`.
    static func quad(_ texture: TextureID, shader: SpriteShader = .standard, blendMode: BlendMode = .alpha) -> SpriteFrame {
        var frame = SpriteFrame()
        frame.vertices = [Vector2(0, 0), Vector2(10, 0), Vector2(10, 10), Vector2(0, 10)].map {
            SpriteVertex(position: $0, color: .white, texCoord: $0 / 10)
        }
        frame.indices = [0, 1, 2, 0, 2, 3]
        frame.batches = [DrawBatch(texture: texture, blendMode: blendMode, shader: shader, indexRange: 0 ..< 6)]
        return frame
    }

    @Suite struct Backend {

        let store = TextureStore()

        func frame<T>(_ backend: GLES2SpriteBackend, _ draw: () throws -> T) rethrows -> T {
            backend.beginFrame(width: 64, height: 32)
            defer { backend.endFrame() }
            return try draw()
        }

        @Test func drawingNeedsAFrame() {
            let backend = GLES2SpriteBackend(store: store)
            #expect(throws: GLES2SpriteBackend.NotDrawing.self) {
                try backend.render(SpriteFrame(), clearColor: .black)
            }
        }

        @Test func aQuadIsOneDrawWithShortIndices() throws {
            let backend = GLES2SpriteBackend(store: store)
            let texture = try backend.makeTexture(PixelBuffer(width: 3, height: 5), filtering: .nearest)
            fake_gl_reset()
            try frame(backend) {
                try backend.render(FakeGLTests.quad(texture.id), clearColor: Color(red: 1, green: 0, blue: 0, alpha: 0.5))
            }
            #expect(backend.drawableSize == Vector2(64, 32))
            #expect(glCalls("glViewport") == ["glViewport(0, 0, 64, 32)"])
            #expect(glCalls("glClearColor") == ["glClearColor(0.5, 0, 0, 0.5)"])
            // The texture goes up on first use, as RGBA bytes.
            #expect(glCalls("glTexImage2D") == ["glTexImage2D(0x0DE1, 0, 6408, 3, 5, 0, 0x1908, 0x1401, *)"])
            #expect(glCalls("glCreateProgram").count == 1)
            #expect(glCalls("glBindAttribLocation").count == 3)
            #expect(glCalls("glBlendFuncSeparate") == ["glBlendFuncSeparate(0x0001, 0x0303, 0x0001, 0x0303)"])
            // 4 vertices of 8 floats, and 6 UInt16 indices.
            #expect(glCalls("glBufferData") == ["glBufferData(0x8892, 128, *, 0x88E0)", "glBufferData(0x8893, 12, *, 0x88E0)"])
            #expect(glCalls("glDrawElements") == ["glDrawElements(0x0004, 6, 0x1403, 0)"])
        }

        @Test func uploadsAreKeptUntilTheContextIsLost() throws {
            let backend = GLES2SpriteBackend(store: store)
            let texture = try backend.makeTexture(PixelBuffer(width: 1, height: 1), filtering: .linear)
            try frame(backend) { try backend.render(FakeGLTests.quad(texture.id), clearColor: .black) }
            fake_gl_reset()
            try frame(backend) { try backend.render(FakeGLTests.quad(texture.id), clearColor: .black) }
            #expect(glCalls("glTexImage2D").isEmpty)
            #expect(glCalls("glCreateProgram").isEmpty)

            backend.contextLost()
            fake_gl_reset()
            try frame(backend) { try backend.render(FakeGLTests.quad(texture.id), clearColor: .black) }
            #expect(glCalls("glTexImage2D").count == 1)
            #expect(glCalls("glCreateProgram").count == 1)
            #expect(glCalls("glGenBuffers").count == 2)
        }

        @Test func changedPixelsGoUpAgain() throws {
            let backend = GLES2SpriteBackend(store: store)
            let texture = try backend.makeTexture(PixelBuffer(width: 1, height: 1), filtering: .linear)
            try frame(backend) { try backend.render(FakeGLTests.quad(texture.id), clearColor: .black) }
            try backend.updateTexture(texture, with: PixelBuffer(width: 1, height: 1, fill: .white))
            fake_gl_reset()
            try frame(backend) { try backend.render(FakeGLTests.quad(texture.id), clearColor: .black) }
            #expect(glCalls("glTexImage2D").count == 1)
            #expect(glCalls("glGenTextures").isEmpty)
        }

        @Test func destroyedTexturesAreDeletedInTheNextFrame() throws {
            let backend = GLES2SpriteBackend(store: store)
            let texture = try backend.makeTexture(PixelBuffer(width: 1, height: 1), filtering: .linear)
            try frame(backend) { try backend.render(FakeGLTests.quad(texture.id), clearColor: .black) }
            backend.destroyTexture(texture)
            fake_gl_reset()
            try frame(backend) { try backend.render(SpriteFrame(), clearColor: .black) }
            #expect(glCalls("glDeleteTextures").count == 1)
            #expect(!store.contains(texture.id))
        }

        @Test func noTextureSamplesWhite() throws {
            let backend = GLES2SpriteBackend(store: store)
            fake_gl_reset()
            try frame(backend) { try backend.render(FakeGLTests.quad(.none), clearColor: .black) }
            #expect(glCalls("glTexImage2D") == ["glTexImage2D(0x0DE1, 0, 6408, 1, 1, 0, 0x1908, 0x1401, *)"])
        }

        @Test func layersAreFramebuffersTheSizeOfTheTarget() throws {
            let backend = GLES2SpriteBackend(store: store)
            var frame = FakeGLTests.quad(.layer(0))
            frame.layers = [RenderLayer(frame: FakeGLTests.quad(.none, blendMode: .add))]
            fake_gl_reset()
            try self.frame(backend) { try backend.render(frame, clearColor: .black) }
            #expect(glCalls("glTexImage2D").contains("glTexImage2D(0x0DE1, 0, 6408, 64, 32, 0, 0x1908, 0x1401, null)"))
            #expect(glCalls("glGenFramebuffers").count == 1)
            // Into the layer, adding adds alpha; then the layer goes onto the screen.
            #expect(glCalls("glBlendFuncSeparate") == ["glBlendFuncSeparate(0x0001, 0x0001, 0x0001, 0x0001)",
                                                       "glBlendFuncSeparate(0x0001, 0x0303, 0x0001, 0x0303)"])
            #expect(glCalls("glDrawElements").count == 2)
            // Layers are kept for the next frame of the same size.
            fake_gl_reset()
            try self.frame(backend) { try backend.render(frame, clearColor: .black) }
            #expect(glCalls("glGenFramebuffers").isEmpty)
        }

        @Test func blurredImagesTakeTwoPasses() throws {
            let backend = GLES2SpriteBackend(store: store)
            var frame = FakeGLTests.quad(.layer(0), shader: .filter(.gaussianBlur(sigma: 2)))
            frame.layers = [RenderLayer(frame: FakeGLTests.quad(.none))]
            fake_gl_reset()
            try self.frame(backend) { try backend.render(frame, clearColor: .black) }
            // The layer, the copy of the image, and the copy blurred across.
            #expect(glCalls("glGenFramebuffers").count == 3)
            // Into the layer, the copy, across, then down onto the screen.
            #expect(glCalls("glDrawElements").count == 4)
        }

        @Test func renderingIntoATextureReadsItBack() throws {
            let backend = GLES2SpriteBackend(store: store)
            fake_gl_reset()
            let texture = try frame(backend) {
                try backend.makeTexture(rendering: FakeGLTests.quad(.none), size: Vector2(8, 4), clearColor: .clear)
            }
            #expect(texture.size == Vector2(8, 4))
            #expect(store.contains(texture.id))
            #expect(glCalls("glReadPixels") == ["glReadPixels(0, 0, 8, 4, 0x1908, 0x1401, *)"])
            #expect(glCalls("glDeleteFramebuffers").count == 1)
            #expect(throws: GLES2SpriteBackend.NotDrawing.self) {
                try backend.makeTexture(rendering: SpriteFrame(), size: Vector2(1, 1), clearColor: .clear)
            }
        }

        @Test func shadersThatDontCompileDrawPlainly() throws {
            let backend = GLES2SpriteBackend(store: store)
            let program = ShaderProgram(source: "precision mediump float;\nvoid main() { gl_FragColor = vec4(1.0); }")
            let shader = SpriteShader.custom(CustomShading(program: program))
            fake_gl_reset()
            try frame(backend) { try backend.render(FakeGLTests.quad(.none, shader: shader), clearColor: .black) }
            #expect(glCalls("glDrawElements").count == 1)
            #expect(glCalls("glCreateProgram").count == 1, "only the standard program")
        }
    }

    @Suite struct Driver {

        /// Tells what the driver told it.
        final class TestScene: SpriteScene {
            var calls: [String] = []
            var steps: [Duration] = []

            override func didMove(toViewOfSize size: Vector2) {
                calls.append("didMove \(Int(size.x))x\(Int(size.y))")
            }

            override func willMoveFromView() {
                calls.append("willMove")
            }

            override func update(_ deltaTime: Duration) {
                steps.append(deltaTime)
            }
        }

        let surface = TestSurface()

        func frame(_ driver: SpriteSurfaceDriver, at milliseconds: Int64) {
            driver.events.frame(surface, timestamp: milliseconds * 1_000_000, width: 200, height: 100)
        }

        @MainActor @Test func theFirstFrameShowsTheScene() {
            let scene = TestScene(size: Vector2(200, 100))
            let driver = SpriteSurfaceDriver(scene: scene, backend: GLES2SpriteBackend(store: TextureStore()))
            fake_gl_reset()
            frame(driver, at: 1000)
            frame(driver, at: 1016)
            #expect(scene.calls == ["didMove 200x100"])
            #expect(scene.isInView)
            #expect(glCalls("glClear").count == 2)
            driver.stop()
            #expect(scene.calls == ["didMove 200x100", "willMove"])
            // Shown again on the next frame.
            frame(driver, at: 2000)
            #expect(scene.calls.last == "didMove 200x100")
        }

        @MainActor @Test func framesAdvanceByTheTimeBetweenThemAtMostATenth() {
            let scene = TestScene(size: Vector2(200, 100))
            let driver = SpriteSurfaceDriver(scene: scene, backend: GLES2SpriteBackend(store: TextureStore()))
            frame(driver, at: 1000)
            frame(driver, at: 1016)
            frame(driver, at: 5000)
            #expect(scene.steps == [.zero, .milliseconds(16), .milliseconds(100)])
        }

        @MainActor @Test func aPausedSceneDrawsWithoutAdvancing() {
            let scene = TestScene(size: Vector2(200, 100))
            let driver = SpriteSurfaceDriver(scene: scene, backend: GLES2SpriteBackend(store: TextureStore()))
            driver.isPaused = true
            fake_gl_reset()
            frame(driver, at: 1000)
            #expect(scene.steps.isEmpty)
            #expect(glCalls("glClear").count == 1)
        }

        @MainActor @Test func anotherSceneReplacesTheFirst() {
            let first = TestScene(size: Vector2(200, 100))
            let second = TestScene(size: Vector2(200, 100))
            let driver = SpriteSurfaceDriver(scene: first, backend: GLES2SpriteBackend(store: TextureStore()))
            frame(driver, at: 1000)
            driver.scene = second
            frame(driver, at: 1016)
            #expect(first.calls == ["didMove 200x100", "willMove"])
            #expect(second.calls == ["didMove 200x100"])
            #expect(second.steps == [.zero])
        }

        @MainActor @Test func pointersArriveInSceneCoordinates() {
            // A 200 by 100 scene fitted into 400 by 400 pixels: twice the size, 100 pixels down.
            let scene = TestScene(size: Vector2(200, 100))
            scene.scaleMode = .aspectFit
            scene.anchorPoint = Vector2(0.5, 0.5)
            let input = SpriteInput()
            let driver = SpriteSurfaceDriver(scene: scene, backend: GLES2SpriteBackend(store: TextureStore()))
            driver.input = input
            var reported: [ScenePointer] = []
            driver.onPointer = { reported.append($0) }
            driver.events.frame(surface, timestamp: 0, width: 400, height: 400)
            driver.events.pointer(surface, id: 3, kind: PointerKind.touch.rawValue, phase: PointerPhase.down.rawValue,
                                  x: 200, y: 200, buttons: 1, timestamp: 7)
            driver.events.pointer(surface, id: 3, kind: PointerKind.touch.rawValue, phase: PointerPhase.move.rawValue,
                                  x: 0, y: 100, buttons: 1, timestamp: 8)
            #expect(reported.map(\.location) == [Vector2(0, 0), Vector2(-100, 50)])
            #expect(reported[1].viewLocation == Vector2(0, 100))
            #expect(input.pointers[3]?.location == Vector2(-100, 50))
            driver.events.pointer(surface, id: 3, kind: PointerKind.touch.rawValue, phase: PointerPhase.up.rawValue,
                                  x: 0, y: 100, buttons: 0, timestamp: 9)
            #expect(input.pointers.isEmpty)
        }

        @MainActor @Test func keysAreHeldUntilReleasedOrFocusIsLost() {
            let scene = TestScene(size: Vector2(200, 100))
            let input = SpriteInput()
            let driver = SpriteSurfaceDriver(scene: scene, backend: GLES2SpriteBackend(store: TextureStore()))
            driver.input = input
            var keys: [KeyCode] = []
            driver.onKey = { keys.append($0.code) }
            driver.events.key(surface, code: KeyCode.left.rawValue, pressed: true, modifiers: 0, isRepeat: false, timestamp: 0)
            driver.events.key(surface, code: KeyCode.space.rawValue, pressed: true, modifiers: 0, isRepeat: false, timestamp: 0)
            #expect(input.isPressed(.left) && input.isPressed(.space))
            driver.events.key(surface, code: KeyCode.space.rawValue, pressed: false, modifiers: 0, isRepeat: false, timestamp: 0)
            #expect(input.isPressed(.left) && !input.isPressed(.space))
            driver.events.focus(surface, focused: false)
            #expect(!input.isPressed(.left))
            #expect(keys == [.left, .space, .space])
        }
    }
}

@Suite struct ProgramSourceTests {

    @Test func everyProgramIsGLSLES() {
        let kinds: [GLES2Program.Kind] = [.standard, .distanceField, .lit, .shadow, .filter,
                                          .custom(ShaderProgram(source: "void main() { gl_FragColor = SKDefaultShading(); }"))]
        for kind in kinds {
            let source = GLES2Program.fragmentSource(kind)
            #expect(source?.hasPrefix("#version 100\n") == true)
            #expect(source?.contains("precision mediump float;") == true)
        }
    }

    @Test func precisionStatementsFailAsInSpriteKit() {
        let program = ShaderProgram(source: "precision highp float;\nvoid main() { gl_FragColor = vec4(1.0); }")
        #expect(GLES2Program.fragmentSource(.custom(program)) == nil)
    }
}
