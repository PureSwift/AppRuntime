//
//  GLES2SceneBackend.swift
//  DynamicScene
//

import CGLES2
import SceneCore
import SceneGL

/// Draws swift-scene's frames with OpenGL ES 2.0 on a `Surface`: swift-scene's
/// own `OpenGLRenderer`, in its ES 2.0 dialect, loading the guest's `gl*`
/// imports by name.
///
/// GL is current only while a surface draws a frame, so frames are drawn
/// between ``beginFrame(width:height:)`` and ``endFrame()``, as `SceneView`
/// does; `SceneRenderer.render(target:)` goes in between.
///
/// - The renderer is made on the first frame, in the surface's context.
///   After ``contextLost()`` it's made again, and meshes and textures upload
///   again from the `MeshBuffer`s and images the scene keeps.
/// - Textures that aren't images in memory, such as a baked scene's
///   `.path` textures, are read through ``textureLoader``: by default from
///   ``SceneAssets/shared``.
/// - ES 2.0 draws what GLSL ES 1.00 can: no post-processing, environment
///   reflections or backgrounds, shader modifiers or multisampling.
///   32-bit indices need `OES_element_index_uint`, or are made 16-bit.
public final class GLES2SceneBackend: RenderBackend {

    public typealias CommandBuffer = RecordedCommandBuffer

    /// Resolves textures that aren't already images in memory; nil draws
    /// them untextured.
    public var textureLoader: ((TextureSource) -> ImageBuffer?)? {
        didSet { renderer?.textureLoader = textureLoader }
    }

    /// The renderer, once a frame has made it.
    public private(set) var renderer: OpenGLRenderer?

    /// Whether a surface's frame is being drawn, so GL is current.
    public private(set) var isDrawing = false

    /// Why the renderer couldn't be made in this context: it isn't tried
    /// again until the context is.
    public private(set) var failure: GLError?

    /// - Parameter assets: Where `.path` and `.named` textures are read from.
    public init(assets: SceneAssets = .shared) {
        self.textureLoader = assets.textureLoader
    }

    // MARK: Frames

    /// GL is current: the surface's frame has begun.
    public func beginFrame(width: Int32, height: Int32) {
        isDrawing = true
    }

    /// The frame is done; GL isn't current any more.
    public func endFrame() {
        isDrawing = false
    }

    /// The context is gone, and every GL object with it. The renderer is
    /// dropped without deleting anything, and made again in the next frame.
    public func contextLost() {
        renderer = nil
        failure = nil
    }

    // MARK: RenderBackend

    public func beginFrame(target: RenderTargetDescriptor) throws(RenderError) -> RecordedCommandBuffer {
        guard isDrawing else { throw .targetUnavailable }
        _ = try preparedRenderer()
        return RecordedCommandBuffer(target: target)
    }

    public func endFrame(_ commands: consuming RecordedCommandBuffer) throws(RenderError) {
        guard isDrawing, let renderer else { throw .targetUnavailable }
        renderer.draw(commands)
    }

    private func preparedRenderer() throws(RenderError) -> OpenGLRenderer {
        if let renderer {
            return renderer
        }
        if let failure {
            throw .backendFailure(Self.describe(failure))
        }
        do throws(GLError) {
            let renderer = try OpenGLRenderer(loader: Self.function(named:), dialect: .openGLES20)
            renderer.textureLoader = textureLoader
            self.renderer = renderer
            return renderer
        } catch {
            failure = error
            throw .backendFailure(Self.describe(error))
        }
    }

    // MARK: GL

    /// A GL function by name: the guest's own import of it.
    static func function(named name: String) -> UnsafeRawPointer? {
        name.withCString { UnsafeRawPointer(rt_gles2_function($0)) }
    }

    /// Embedded Swift can't print an enum by reflection.
    static func describe(_ error: GLError) -> String {
        switch error {
        case let .missingFunction(name):
            "no GL function \(name)"
        case let .shaderCompilation(log):
            "a shader didn't compile: \(log)"
        case let .programLink(log):
            "the program didn't link: \(log)"
        case let .incompleteFramebuffer(status):
            "framebuffer incomplete: \(status)"
        }
    }
}
