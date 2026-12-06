//
//  GLES2Program.swift
//  DynamicSprite
//

import DynamicGraphics
import SpriteCore
import SpriteGLSL

/// A linked GL program with SpriteGLSL's vertex shader, and the locations
/// of the uniforms it was asked for.
final class GLES2Program {

    /// Which fragment shader a program runs.
    enum Kind: Hashable {
        case standard
        case distanceField
        case lit
        case shadow
        case filter
        case custom(ShaderProgram)
    }

    let id: GLuint

    private var locations: [String: GLint] = [:]

    private init(id: GLuint) {
        self.id = id
    }

    /// A uniform's location, -1 when the program has none of that name.
    func location(_ name: String) -> GLint {
        if let location = locations[name] { return location }
        let location = withGLString(name) { glGetUniformLocation(id, $0) }
        locations[name] = location
        return location
    }

    /// The fragment shader's source in GLSL ES 1.00.
    static func fragmentSource(_ kind: Kind) -> String? {
        switch kind {
        case .standard:
            SpriteShaderSource.fragment(source: SpriteShaderSource.standard, declarations: [], dialect: .es)
        case .distanceField:
            SpriteShaderSource.fragment(source: SpriteShaderSource.distanceField, declarations: [], dialect: .es)
        case .lit:
            SpriteShaderSource.fragment(source: LitSpriteShading.source, declarations: [], dialect: .es)
        case .shadow:
            SpriteShaderSource.fragment(source: ShadowShading.source, declarations: [], dialect: .es)
        case .filter:
            SpriteShaderSource.fragment(source: FilterShading.source, declarations: [], dialect: .es)
        case let .custom(program):
            // SpriteKit fails to compile these, and draws the sprite plainly.
            SpriteShaderSource.hasPrecisionStatement(program.source)
                ? nil : SpriteShaderSource.fragment(for: program, dialect: .es)
        }
    }

    /// Compiles and links a program, or `nil` with GL's log printed.
    static func make(_ kind: Kind) -> GLES2Program? {
        guard let fragment = fragmentSource(kind) else {
            print("Shader failed to compile: SpriteKit shaders can't have precision statements.")
            return nil
        }
        guard let vertexShader = compile(SpriteShaderSource.vertex(.es), GL_VERTEX_SHADER) else { return nil }
        defer { glDeleteShader(vertexShader) }
        guard let fragmentShader = compile(fragment, GL_FRAGMENT_SHADER) else { return nil }
        defer { glDeleteShader(fragmentShader) }
        let id = glCreateProgram()
        guard id != 0 else { return nil }
        glAttachShader(id, vertexShader)
        glAttachShader(id, fragmentShader)
        for (location, name) in SpriteShaderSource.attributeNames.enumerated() {
            withGLString(name) { glBindAttribLocation(id, GLuint(location), $0) }
        }
        glLinkProgram(id)
        var status: GLint = 0
        glGetProgramiv(id, GL_LINK_STATUS, &status)
        guard status != 0 else {
            print("Shader failed to link: " + log(program: id))
            glDeleteProgram(id)
            return nil
        }
        return GLES2Program(id: id)
    }

    private static func compile(_ source: String, _ stage: GLenum) -> GLuint? {
        let shader = glCreateShader(stage)
        guard shader != 0 else { return nil }
        var bytes = Array(source.utf8)
        bytes.append(0)
        bytes.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: GLchar.self, capacity: buffer.count) { text in
                var pointer: UnsafePointer<GLchar>? = text
                var length = GLint(buffer.count - 1)
                glShaderSource(shader, 1, &pointer, &length)
            }
        }
        glCompileShader(shader)
        var status: GLint = 0
        glGetShaderiv(shader, GL_COMPILE_STATUS, &status)
        guard status != 0 else {
            print("Shader failed to compile: " + log(shader: shader))
            glDeleteShader(shader)
            return nil
        }
        return shader
    }

    private static func log(shader: GLuint) -> String {
        var length: GLint = 0
        glGetShaderiv(shader, GL_INFO_LOG_LENGTH, &length)
        return text(length) { glGetShaderInfoLog(shader, $0, nil, $1) }
    }

    private static func log(program: GLuint) -> String {
        var length: GLint = 0
        glGetProgramiv(program, GL_INFO_LOG_LENGTH, &length)
        return text(length) { glGetProgramInfoLog(program, $0, nil, $1) }
    }

    private static func text(_ length: GLint, _ read: (GLsizei, UnsafeMutablePointer<GLchar>) -> Void) -> String {
        guard length > 1 else { return "" }
        var bytes = [GLchar](repeating: 0, count: Int(length))
        bytes.withUnsafeMutableBufferPointer { read(GLsizei(length), $0.baseAddress!) }
        var text: [UInt8] = []
        for byte in bytes where byte != 0 {
            text.append(UInt8(bitPattern: Int8(truncatingIfNeeded: byte)))
        }
        return String(decoding: text, as: UTF8.self)
    }
}

/// A NUL-terminated copy of a string, as GL takes names.
func withGLString<T>(_ string: String, _ body: (UnsafePointer<GLchar>) -> T) -> T {
    var bytes = Array(string.utf8)
    bytes.append(0)
    return bytes.withUnsafeBufferPointer { buffer in
        buffer.baseAddress!.withMemoryRebound(to: GLchar.self, capacity: buffer.count, body)
    }
}
