//
//  GLES2SpriteBackend.swift
//  DynamicSprite
//

import DynamicGraphics
import SpriteCore
import SpriteGLSL

/// Draws swift-sprite's frames with OpenGL ES 2.0, under WebGL 1's rules, on
/// a `Surface`: the same drawing as swift-sprite's SDL backend on its OpenGL
/// renderer, with SpriteGLSL's shaders in GLSL ES 1.00.
///
/// GL is current only while a surface draws a frame, so a frame is drawn
/// between ``beginFrame(width:height:)`` and ``endFrame()``, as `SpriteView`
/// does. Textures live in a ``TextureStore`` and are uploaded the first time
/// a frame draws them, so they can be made at any time, and survive a lost
/// context: after ``contextLost()`` everything is made again.
///
/// - Every texture is sampled premultiplied, stored bottom row first, and
///   every draw writes premultiplied color.
/// - Offscreen layers are framebuffers the size of the target, stored top
///   row first.
/// - Vertex data streams through one array buffer and one element buffer,
///   with `UInt16` indices (``BatchGeometry``).
public final class GLES2SpriteBackend: SpriteRenderBackend {

    /// Thrown when asked to draw outside a surface's frame, where GL isn't
    /// current.
    public struct NotDrawing: Error, Sendable {
        public init() { }
    }

    /// Where the textures this draws are kept.
    public let store: TextureStore

    /// The target's size in pixels: the surface's, during a frame.
    public var drawableSize: Vector2 = .zero

    /// Whether a frame is being drawn, so GL is current.
    public private(set) var isDrawing = false

    /// A framebuffer with a texture to draw into.
    struct RenderTarget {
        var framebuffer: GLuint
        var texture: GLuint
        var width: Int32
        var height: Int32

        var size: Vector2 { Vector2(Float(width), Float(height)) }
    }

    private struct Upload {
        var name: GLuint
        var version: Int
    }

    private var uploads: [TextureID: Upload] = [:]
    private var seenDestroyed = 0
    private var white: GLuint = 0
    private var programs: [GLES2Program.Kind: GLES2Program] = [:]
    private var failedPrograms: Set<GLES2Program.Kind> = []
    private var vertexBuffer: GLuint = 0
    private var indexBuffer: GLuint = 0
    private var layers: [RenderTarget] = []
    // Images copied out of layers for shaders, by size, and the same images blurred across.
    private var copies: [SIMD2<Int32>: RenderTarget] = [:]
    private var blurredCopies: [SIMD2<Int32>: RenderTarget] = [:]
    // Whether a blur pass runs along y rather than x.
    private var blursAlongY = false
    // The framebuffer the host draws the surface from.
    private var screen: GLuint = 0

    public init(store: TextureStore = .shared) {
        self.store = store
    }

    // MARK: Frames

    /// GL is current: the surface's frame has begun, `width` by `height`
    /// pixels. Copies of destroyed textures are deleted.
    public func beginFrame(width: Int32, height: Int32) {
        isDrawing = true
        drawableSize = Vector2(Float(width), Float(height))
        var binding: GLint = 0
        glGetIntegerv(GL_FRAMEBUFFER_BINDING, &binding)
        screen = GLuint(bitPattern: binding)
        if seenDestroyed != store.destroyedCount {
            seenDestroyed = store.destroyedCount
            for (id, upload) in uploads where !store.contains(id) {
                var name = upload.name
                glDeleteTextures(1, &name)
                uploads[id] = nil
            }
        }
    }

    /// The frame is done; GL isn't current any more.
    public func endFrame() {
        isDrawing = false
    }

    /// The context is gone, and every GL object with it: they're made again
    /// in the next frame.
    public func contextLost() {
        uploads = [:]
        white = 0
        programs = [:]
        failedPrograms = []
        vertexBuffer = 0
        indexBuffer = 0
        layers = []
        copies = [:]
        blurredCopies = [:]
    }

    // MARK: SpriteRenderBackend

    public func makeTexture(_ pixels: PixelBuffer, filtering: TextureFiltering) throws -> Texture {
        store.makeTexture(pixels, filtering: filtering)
    }

    public func updateTexture(_ texture: Texture, with pixels: PixelBuffer) throws {
        try store.updateTexture(texture, with: pixels)
    }

    public func destroyTexture(_ texture: Texture) {
        store.destroyTexture(texture)
    }

    public func render(_ frame: SpriteFrame, clearColor: Color) throws {
        guard isDrawing else { throw NotDrawing() }
        draw(frame, into: screen, size: drawableSize, intoTexture: false, clearColor: clearColor)
    }

    /// Draws into a framebuffer and reads it back, so the texture is kept in
    /// the store like any other.
    public func makeTexture(rendering frame: SpriteFrame, size: Vector2, clearColor: Color) throws -> Texture {
        guard isDrawing else { throw NotDrawing() }
        let width = Int32(size.x.rounded()), height = Int32(size.y.rounded())
        guard width > 0, height > 0, let target = makeTarget(width: width, height: height) else {
            return store.makeTexture(PixelBuffer(width: max(Int(width), 1), height: max(Int(height), 1)))
        }
        draw(frame, into: target.framebuffer, size: target.size, intoTexture: true, clearColor: clearColor)
        var pixels = [UInt8](repeating: 0, count: Int(width) * Int(height) * 4)
        pixels.withUnsafeMutableBytes { bytes in
            glReadPixels(0, 0, width, height, GL_RGBA, GL_UNSIGNED_BYTE, bytes.baseAddress)
        }
        delete(target)
        glBindFramebuffer(GL_FRAMEBUFFER, screen)
        // Drawn top row first, as layers are.
        let image = Self.unpremultiplied(PixelBuffer(width: Int(width), height: Int(height), pixels: pixels))
        return store.makeTexture(image, filtering: .linear)
    }

    // MARK: Drawing

    /// Draws a frame's layers, then the frame, into `framebuffer`.
    private func draw(_ frame: SpriteFrame, into framebuffer: GLuint, size: Vector2, intoTexture: Bool,
                      clearColor: Color) {
        guard size.x > 0, size.y > 0 else { return }
        let width = Int32(size.x), height = Int32(size.y)
        glDisable(GL_SCISSOR_TEST)
        glDisable(GL_DEPTH_TEST)
        glDisable(GL_CULL_FACE)
        prepareLayers(count: frame.layers.count, width: width, height: height)
        for (index, layer) in frame.layers.enumerated() where index < layers.count {
            glBindFramebuffer(GL_FRAMEBUFFER, layers[index].framebuffer)
            glViewport(0, 0, width, height)
            glClearColor(0, 0, 0, 0)
            glClear(GL_COLOR_BUFFER_BIT)
            drawBatches(of: layer.frame, framebuffer: layers[index].framebuffer, size: size, intoTexture: true)
        }
        glBindFramebuffer(GL_FRAMEBUFFER, framebuffer)
        glViewport(0, 0, width, height)
        let alpha = clearColor.alpha
        glClearColor(clearColor.red * alpha, clearColor.green * alpha, clearColor.blue * alpha, alpha)
        glClear(GL_COLOR_BUFFER_BIT)
        drawBatches(of: frame, framebuffer: framebuffer, size: size, intoTexture: intoTexture)
    }

    private func drawBatches(of frame: SpriteFrame, framebuffer: GLuint, size: Vector2, intoTexture: Bool) {
        for batch in frame.batches where !batch.indexRange.isEmpty {
            let layer = batch.texture.layerIndex.flatMap { layers.indices.contains($0) ? layers[$0] : nil }
            if batch.texture.layerIndex != nil, layer == nil { continue }
            switch batch.shader {
            case .shadow:
                // The batch's texture is the layer of casters; edges are found between pixels.
                guard let layer else { continue }
                _ = draw(batch, of: frame, size: size, intoTexture: intoTexture, kind: .shadow,
                         image: (layer.texture, .linear, layer.size))
                continue
            case .custom, .filter:
                if let layer, drawImage(batch, of: frame, layer: layer, framebuffer: framebuffer, size: size,
                                        intoTexture: intoTexture) {
                    continue
                }
            case .standard, .distanceField, .lit:
                break
            }
            if let layer {
                // A layer composited, already premultiplied, as are the composite's vertex colors.
                _ = draw(batch, of: frame, size: size, intoTexture: intoTexture, kind: .standard,
                         image: (layer.texture, .linear, layer.size)) { vertex in
                    var local = Self.unpremultiplied(vertex)
                    // Layers are stored top row first.
                    local.texCoord.y = 1 - vertex.texCoord.y
                    return local
                }
                continue
            }
            let kind: GLES2Program.Kind
            switch batch.shader {
            case .standard, .shadow, .filter: kind = .standard
            case .distanceField: kind = .distanceField
            case .lit: kind = .lit
            case let .custom(shading): kind = .custom(shading.program)
            }
            if !draw(batch, of: frame, size: size, intoTexture: intoTexture, kind: kind), kind != .standard {
                // A shader that didn't compile draws plainly, as SpriteKit does.
                _ = draw(batch, of: frame, size: size, intoTexture: intoTexture, kind: .standard)
            }
        }
    }

    /// Draws an effect node's or scene's image, the part of a layer a batch
    /// covers, with the batch's custom shader or filter. The shader samples
    /// a copy of just that part, as SpriteKit's do, so `v_tex_coord` runs
    /// from 0 to 1 across it. A blur blurs the copy across into a second one,
    /// then draws that blurred down.
    private func drawImage(_ batch: DrawBatch, of frame: SpriteFrame, layer: RenderTarget, framebuffer: GLuint,
                           size: Vector2, intoTexture: Bool) -> Bool {
        let kind: GLES2Program.Kind
        switch batch.shader {
        case let .custom(shading): kind = .custom(shading.program)
        case .filter: kind = .filter
        default: return false
        }
        guard program(kind) != nil, program(.standard) != nil else { return false }
        var low = Vector2(1, 1), high = Vector2(0, 0)
        for index in frame.indices[batch.indexRange] where Int(index) < frame.vertices.count {
            let coordinate = frame.vertices[Int(index)].texCoord
            low = Vector2(min(low.x, coordinate.x), min(low.y, coordinate.y))
            high = Vector2(max(high.x, coordinate.x), max(high.y, coordinate.y))
        }
        let span = high - low
        let key = SIMD2(Int32((span.x * layer.size.x).rounded()), Int32((span.y * layer.size.y).rounded()))
        guard key.x > 0, key.y > 0 else { return true }
        guard let copy = target(&copies, key) else { return false }
        let copySize = copy.size

        // Copied upside down, so the image is stored bottom row first like other textures.
        glBindFramebuffer(GL_FRAMEBUFFER, copy.framebuffer)
        glViewport(0, 0, key.x, key.y)
        var pass = SpriteFrame()
        pass.vertices = [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)].map { corner in
            let layerRow = low.y + (1 - corner.y) * span.y
            return SpriteVertex(position: corner * copySize, color: .white,
                                texCoord: Vector2(low.x + corner.x * span.x, 1 - layerRow))
        }
        pass.indices = [0, 1, 2, 0, 2, 3]
        let replace = DrawBatch(texture: batch.texture, blendMode: .replace, indexRange: 0 ..< 6)
        _ = draw(replace, of: pass, size: copySize, intoTexture: true, kind: .standard,
                 image: (layer.texture, .nearest, layer.size))
        var image = copy.texture
        if case let .filter(filter) = batch.shader, case .gaussianBlur = filter {
            guard let blurred = target(&blurredCopies, key) else {
                restore(framebuffer, size: size)
                return false
            }
            // The whole copy, blurred across. Drawing into a texture stores rows the other way up
            // from the copy, so the pass samples it upside down to keep them.
            glBindFramebuffer(GL_FRAMEBUFFER, blurred.framebuffer)
            glViewport(0, 0, key.x, key.y)
            pass.vertices = [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)].map {
                SpriteVertex(position: $0 * copySize, color: .white, texCoord: Vector2($0.x, 1 - $0.y))
            }
            let across = DrawBatch(texture: batch.texture, blendMode: .replace, shader: batch.shader, indexRange: 0 ..< 6)
            blursAlongY = false
            _ = draw(across, of: pass, size: copySize, intoTexture: true, kind: .filter,
                     image: (copy.texture, .nearest, copySize))
            image = blurred.texture
            blursAlongY = true
        }
        defer { blursAlongY = false }
        restore(framebuffer, size: size)
        return draw(batch, of: frame, size: size, intoTexture: intoTexture, kind: kind,
                    image: (image, .nearest, copySize)) { vertex in
            var local = Self.unpremultiplied(vertex)
            local.texCoord = Vector2(span.x > 0 ? (vertex.texCoord.x - low.x) / span.x : 0,
                                     span.y > 0 ? (vertex.texCoord.y - low.y) / span.y : 0)
            return local
        }
    }

    private func restore(_ framebuffer: GLuint, size: Vector2) {
        glBindFramebuffer(GL_FRAMEBUFFER, framebuffer)
        glViewport(0, 0, Int32(size.x), Int32(size.y))
    }

    /// Draws a batch with a program into the bound framebuffer, `size`
    /// pixels. `image`, when given, is what unit 0 samples in place of the
    /// batch's texture. Returns `false`, having drawn nothing, when the
    /// program doesn't link.
    private func draw(_ batch: DrawBatch, of frame: SpriteFrame, size: Vector2, intoTexture: Bool,
                      kind: GLES2Program.Kind, image: (name: GLuint, filtering: TextureFiltering, size: Vector2)? = nil,
                      vertex: (SpriteVertex) -> SpriteVertex = { $0 }) -> Bool {
        guard let program = program(kind) else { return false }
        glUseProgram(program.id)
        setVector(program.location(SpriteShaderSource.transformUniform), intoTexture
            ? [2 / size.x, 2 / size.y, -1, -1]
            : [2 / size.x, -2 / size.y, -1, 1])
        setVector(program.location(SpriteShaderSource.fragmentRowUniform), intoTexture ? [0, 1] : [size.y, -1])

        // Textures by unit: the sprite's own, then the shader's.
        var units: [(uniform: String, name: GLuint, filtering: TextureFiltering)] = []
        if let image {
            units.append(("u_texture", image.name, image.filtering))
        } else {
            units.append(("u_texture", textureName(batch.texture), filtering(batch.texture)))
        }
        switch batch.shader {
        case let .custom(shading):
            for (declaration, value) in zip(shading.program.uniforms, shading.uniforms) {
                if case let .texture(texture) = value {
                    let id = texture.id.layerIndex == nil ? texture.id : .none
                    units.append((declaration.name, textureName(id), filtering(id)))
                }
            }
        case let .lit(lighting):
            let id = lighting.normalTexture?.id ?? .none
            units.append((LitSpriteShading.normalSampler, textureName(id), filtering(id)))
        default:
            break
        }
        for (unit, texture) in units.enumerated() {
            glActiveTexture(GL_TEXTURE0 + GLenum(unit))
            glBindTexture(GL_TEXTURE_2D, texture.name)
            let filter = GLint(bitPattern: texture.filtering == .nearest ? GL_NEAREST : GL_LINEAR)
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, filter)
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, filter)
            glUniform1i(program.location(texture.uniform), GLint(unit))
        }
        glActiveTexture(GL_TEXTURE0)

        switch batch.shader {
        case let .custom(shading) where kind != .standard:
            var time = shading.time
            glUniform1fv(program.location("u_time"), 1, &time)
            var pathLength = shading.pathLength
            glUniform1fv(program.location("u_path_length"), 1, &pathLength)
            setVector(program.location(SpriteShaderSource.pathDistanceUniform),
                      [shading.pathDistance.scale, shading.pathDistance.offset])
            for (declaration, value) in zip(shading.program.uniforms, shading.uniforms) {
                setUniform(program.location(declaration.name), value)
            }
            for (declaration, value) in zip(shading.program.attributes, shading.attributes) {
                setUniform(program.location(declaration.name), value)
            }
        case let .distanceField(smoothing) where kind == .distanceField:
            var value = smoothing
            glUniform1fv(program.location(SpriteShaderSource.smoothingUniform), 1, &value)
        case let .lit(lighting) where kind == .lit:
            setUniforms(LitSpriteShading.uniforms(for: lighting), LitSpriteShading.slots, in: program)
        case let .shadow(shadow) where kind == .shadow:
            setUniforms(ShadowShading.uniforms(for: shadow, size: size), ShadowShading.slots, in: program)
        case let .filter(filter) where kind == .filter:
            // One pixel of the image sampled is one texture coordinate step.
            let textureSize = image?.size ?? size
            setUniforms(FilterShading.uniforms(for: filter, alongY: blursAlongY, textureSize: textureSize),
                        FilterShading.slots, in: program)
        default:
            break
        }
        let custom: Bool
        switch kind {
        case .custom, .lit: custom = true
        default: custom = false
        }
        BlendState(batch.blendMode, intoTexture: intoTexture, custom: custom).apply()

        for geometry in BatchGeometry.draws(frame.indices[batch.indexRange], of: frame.vertices, transform: vertex) {
            submit(geometry)
        }
        return true
    }

    /// Streams one draw's vertices and indices and draws its triangles.
    private func submit(_ geometry: BatchGeometry) {
        if vertexBuffer == 0 { glGenBuffers(1, &vertexBuffer) }
        if indexBuffer == 0 { glGenBuffers(1, &indexBuffer) }
        glBindBuffer(GL_ARRAY_BUFFER, vertexBuffer)
        geometry.vertices.withUnsafeBytes { bytes in
            glBufferData(GL_ARRAY_BUFFER, bytes.count, bytes.baseAddress, GL_STREAM_DRAW)
        }
        glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, indexBuffer)
        geometry.indices.withUnsafeBytes { bytes in
            glBufferData(GL_ELEMENT_ARRAY_BUFFER, bytes.count, bytes.baseAddress, GL_STREAM_DRAW)
        }
        let stride = GLsizei(BatchGeometry.stride)
        glVertexAttribPointer(GLuint(SpriteShaderSource.positionLocation), 2, GL_FLOAT, GLboolean(0), stride, nil)
        glVertexAttribPointer(GLuint(SpriteShaderSource.colorLocation), 4, GL_FLOAT, GLboolean(0), stride,
                              UnsafeRawPointer(bitPattern: BatchGeometry.colorOffset))
        glVertexAttribPointer(GLuint(SpriteShaderSource.textureCoordinateLocation), 2, GL_FLOAT, GLboolean(0), stride,
                              UnsafeRawPointer(bitPattern: BatchGeometry.textureCoordinateOffset))
        glEnableVertexAttribArray(GLuint(SpriteShaderSource.positionLocation))
        glEnableVertexAttribArray(GLuint(SpriteShaderSource.colorLocation))
        glEnableVertexAttribArray(GLuint(SpriteShaderSource.textureCoordinateLocation))
        glDrawElements(GL_TRIANGLES, GLsizei(geometry.indices.count), GL_UNSIGNED_SHORT, nil)
    }

    // MARK: Programs and uniforms

    private func program(_ kind: GLES2Program.Kind) -> GLES2Program? {
        if let program = programs[kind] { return program }
        guard !failedPrograms.contains(kind) else { return nil }
        guard let program = GLES2Program.make(kind) else {
            failedPrograms.insert(kind)
            return nil
        }
        programs[kind] = program
        return program
    }

    private func setVector(_ location: GLint, _ values: [Float]) {
        guard location >= 0 else { return }
        values.withUnsafeBufferPointer { buffer in
            switch buffer.count {
            case 2: glUniform2fv(location, 1, buffer.baseAddress)
            default: glUniform4fv(location, 1, buffer.baseAddress)
            }
        }
    }

    /// Sets a built-in shading's `vec4` uniforms from its floats.
    private func setUniforms(_ values: [Float], _ slots: [UniformSlot], in program: GLES2Program) {
        values.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for slot in slots {
                glUniform4fv(program.location(slot.name), GLsizei(slot.count), base + slot.offset)
            }
        }
    }

    private func setUniform(_ location: GLint, _ value: ShaderValue) {
        guard location >= 0 else { return }
        let components = value.components
        components.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress
            let transpose = GLboolean(0)
            switch value.type {
            case .float: glUniform1fv(location, 1, base)
            case .vector2: glUniform2fv(location, 1, base)
            case .vector3: glUniform3fv(location, 1, base)
            case .vector4: glUniform4fv(location, 1, base)
            case .matrix2: glUniformMatrix2fv(location, 1, transpose, base)
            case .matrix3: glUniformMatrix3fv(location, 1, transpose, base)
            case .matrix4: glUniformMatrix4fv(location, 1, transpose, base)
            case .texture: break
            }
        }
    }

    // MARK: Textures

    private func filtering(_ id: TextureID) -> TextureFiltering {
        store.entries[id]?.filtering ?? .nearest
    }

    /// The GL name of a texture's upload, made or refreshed as needed;
    /// white for no texture, or one the store doesn't have.
    private func textureName(_ id: TextureID) -> GLuint {
        guard let entry = store.entries[id] else { return whiteTexture() }
        if let upload = uploads[id], upload.version == entry.version { return upload.name }
        var name = uploads[id]?.name ?? 0
        if name == 0 { glGenTextures(1, &name) }
        upload(entry.pixels, to: name)
        uploads[id] = Upload(name: name, version: entry.version)
        return name
    }

    private func whiteTexture() -> GLuint {
        if white == 0 {
            glGenTextures(1, &white)
            upload(PixelBuffer(width: 1, height: 1, fill: .white), to: white)
        }
        return white
    }

    /// Uploads pixels as they are, clamped: GL ES 2.0 samples textures of any
    /// size only clamped and without mipmaps.
    private func upload(_ pixels: PixelBuffer, to name: GLuint) {
        glBindTexture(GL_TEXTURE_2D, name)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        pixels.pixels.withUnsafeBytes { bytes in
            glTexImage2D(GL_TEXTURE_2D, 0, GLint(bitPattern: GL_RGBA), GLsizei(pixels.width), GLsizei(pixels.height), 0,
                         GL_RGBA, GL_UNSIGNED_BYTE, bytes.baseAddress)
        }
        setClampedSampling()
    }

    private func setClampedSampling() {
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GLint(bitPattern: GL_CLAMP_TO_EDGE))
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GLint(bitPattern: GL_CLAMP_TO_EDGE))
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GLint(bitPattern: GL_LINEAR))
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GLint(bitPattern: GL_LINEAR))
    }

    // MARK: Render targets

    /// One target per layer, each the size of the frame's target.
    private func prepareLayers(count: Int, width: Int32, height: Int32) {
        if let first = layers.first, first.width != width || first.height != height {
            for layer in layers { delete(layer) }
            layers = []
        }
        while layers.count < count, let target = makeTarget(width: width, height: height) {
            layers.append(target)
        }
    }

    private func target(_ targets: inout [SIMD2<Int32>: RenderTarget], _ size: SIMD2<Int32>) -> RenderTarget? {
        if let target = targets[size] { return target }
        guard let target = makeTarget(width: size.x, height: size.y) else { return nil }
        targets[size] = target
        return target
    }

    private func makeTarget(width: Int32, height: Int32) -> RenderTarget? {
        var texture: GLuint = 0
        glGenTextures(1, &texture)
        glBindTexture(GL_TEXTURE_2D, texture)
        glTexImage2D(GL_TEXTURE_2D, 0, GLint(bitPattern: GL_RGBA), width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, nil)
        setClampedSampling()
        var framebuffer: GLuint = 0
        glGenFramebuffers(1, &framebuffer)
        glBindFramebuffer(GL_FRAMEBUFFER, framebuffer)
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0)
        let target = RenderTarget(framebuffer: framebuffer, texture: texture, width: width, height: height)
        guard glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE else {
            delete(target)
            return nil
        }
        return target
    }

    private func delete(_ target: RenderTarget) {
        var framebuffer = target.framebuffer, texture = target.texture
        glDeleteFramebuffers(1, &framebuffer)
        glDeleteTextures(1, &texture)
    }

    // MARK: Pixels

    /// A vertex with straight color: shaders premultiply colors themselves.
    static func unpremultiplied(_ vertex: SpriteVertex) -> SpriteVertex {
        var result = vertex
        let alpha = vertex.color.alpha
        if alpha > 0 {
            result.color = Color(red: vertex.color.red / alpha, green: vertex.color.green / alpha,
                                 blue: vertex.color.blue / alpha, alpha: alpha)
        }
        return result
    }

    /// Straight color from premultiplied pixels.
    static func unpremultiplied(_ image: PixelBuffer) -> PixelBuffer {
        var result = image
        var offset = 0
        while offset + 3 < result.pixels.count {
            let alpha = UInt16(result.pixels[offset + 3])
            if alpha > 0, alpha < 255 {
                for channel in 0 ..< 3 {
                    let value = (UInt16(result.pixels[offset + channel]) * 255 + alpha / 2) / alpha
                    result.pixels[offset + channel] = UInt8(min(value, 255))
                }
            }
            offset += 4
        }
        return result
    }
}
