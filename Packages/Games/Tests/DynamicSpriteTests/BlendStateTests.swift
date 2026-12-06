import Testing
import DynamicGraphics
@testable import DynamicSprite

@Suite struct BlendStateTests {

    func factors(_ state: BlendState) -> [GLenum]? {
        state.factors.map { [$0.sourceColor, $0.destinationColor, $0.sourceAlpha, $0.destinationAlpha] }
    }

    @Test func alphaIsPremultipliedSourceOver() {
        let expected = [GL_ONE, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA]
        #expect(factors(BlendState(.alpha, intoTexture: false)) == expected)
        #expect(factors(BlendState(.alpha, intoTexture: true)) == expected)
    }

    @Test func addingIntoALayerAddsAlphaToo() {
        #expect(factors(BlendState(.add, intoTexture: false)) == [GL_ONE, GL_ONE, GL_ZERO, GL_ONE])
        #expect(factors(BlendState(.add, intoTexture: true)) == [GL_ONE, GL_ONE, GL_ONE, GL_ONE])
    }

    @Test func customShadersMultiplyByTheDestinationAlone() {
        #expect(factors(BlendState(.multiply, intoTexture: false)) == [GL_DST_COLOR, GL_ONE_MINUS_SRC_ALPHA, GL_ZERO, GL_ONE])
        #expect(factors(BlendState(.multiply, intoTexture: false, custom: true)) == [GL_DST_COLOR, GL_ZERO, GL_ZERO, GL_ONE])
    }

    @Test func screenAndReplace() {
        #expect(factors(BlendState(.screen, intoTexture: false))
            == [GL_ONE, GL_ONE_MINUS_SRC_COLOR, GL_ONE, GL_ONE_MINUS_SRC_ALPHA])
        #expect(BlendState(.replace, intoTexture: false).factors == nil)
    }
}
