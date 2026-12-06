//
//  BlendState.swift
//  DynamicSprite
//

import DynamicGraphics
import SpriteCore

/// How a draw blends into its target. Everything here draws premultiplied
/// color, so these are SDL's premultiplied modes, as swift-sprite's SDL
/// backend blends textures and layers.
struct BlendState: Equatable {

    /// `nil` draws without blending, replacing what's there.
    var factors: (sourceColor: GLenum, destinationColor: GLenum, sourceAlpha: GLenum, destinationAlpha: GLenum)?

    static func == (lhs: BlendState, rhs: BlendState) -> Bool {
        switch (lhs.factors, rhs.factors) {
        case (nil, nil): true
        case let (left?, right?):
            left.sourceColor == right.sourceColor && left.destinationColor == right.destinationColor
                && left.sourceAlpha == right.sourceAlpha && left.destinationAlpha == right.destinationAlpha
        default: false
        }
    }

    /// - Parameters:
    ///   - intoTexture: Drawing into a transparent layer, where additive
    ///     blending also adds alpha, so that what it adds shows.
    ///   - custom: A custom or lit shader's draw, which multiplies as
    ///     SpriteKit's shaders were measured to: by the destination alone.
    init(_ mode: BlendMode, intoTexture: Bool, custom: Bool = false) {
        let keepAlpha = (GL_ZERO, GL_ONE)
        switch mode {
        case .alpha:
            factors = (GL_ONE, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
        case .add:
            let alpha = intoTexture ? (GL_ONE, GL_ONE) : keepAlpha
            factors = (GL_ONE, GL_ONE, alpha.0, alpha.1)
        case .multiply:
            factors = (GL_DST_COLOR, custom ? GL_ZERO : GL_ONE_MINUS_SRC_ALPHA, keepAlpha.0, keepAlpha.1)
        case .screen:
            factors = (GL_ONE, GL_ONE_MINUS_SRC_COLOR, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
        case .replace:
            factors = nil
        }
    }

    /// Sets GL's blending. The context must be current.
    func apply() {
        guard let factors else {
            glDisable(GL_BLEND)
            return
        }
        glEnable(GL_BLEND)
        glBlendEquation(GL_FUNC_ADD)
        glBlendFuncSeparate(factors.sourceColor, factors.destinationColor, factors.sourceAlpha, factors.destinationAlpha)
    }
}
