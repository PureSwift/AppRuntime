import Testing
import SpriteCore
@testable import DynamicSprite

@Suite struct BatchGeometryTests {

    func vertices(_ count: Int) -> [SpriteVertex] {
        (0 ..< count).map { index in
            SpriteVertex(position: Vector2(Float(index), 0), color: .white, texCoord: .zero)
        }
    }

    @Test func indicesAreRebasedOnTheLowestVertex() {
        let draws = BatchGeometry.draws([10, 11, 12, 10, 12, 13], of: vertices(20))
        #expect(draws.count == 1)
        #expect(draws[0].indices == [0, 1, 2, 0, 2, 3])
        // Only the vertices from the lowest to the highest go up, interleaved.
        #expect(draws[0].vertexCount == 4)
        #expect(Array(draws[0].vertices.prefix(8)) == [10, 0, 1, 1, 1, 1, 0, 0])
    }

    @Test func verticesPassThroughTheTransform() {
        let draws = BatchGeometry.draws([0, 1, 2], of: vertices(3)) { vertex in
            var moved = vertex
            moved.position.y = 5
            return moved
        }
        #expect(draws[0].vertices[1] == 5 && draws[0].vertices[9] == 5 && draws[0].vertices[17] == 5)
    }

    @Test func aBatchSpanningTooManyVerticesIsSplitByTriangle() {
        // Triangles far apart, with room for four vertices a draw: each gets its own.
        let draws = BatchGeometry.draws([0, 1, 2, 7, 8, 9, 0, 2, 1], of: vertices(10), maximumVertices: 4)
        #expect(draws.map(\.indices) == [[0, 1, 2], [0, 1, 2], [0, 1, 2]])
        let xs = draws.map { draw in stride(from: 0, to: draw.vertices.count, by: 8).map { draw.vertices[$0] } }
        #expect(xs == [[0, 1, 2], [7, 8, 9], [0, 2, 1]])
    }

    @Test func splitDrawsShareTheVerticesTheirTrianglesShare() {
        // A quad spanning more than the limit stays one draw of four vertices.
        let draws = BatchGeometry.draws([0, 1, 9, 0, 9, 8], of: vertices(10), maximumVertices: 4)
        #expect(draws.count == 1)
        #expect(draws[0].indices == [0, 1, 2, 0, 2, 3])
        #expect(draws[0].vertexCount == 4)
    }

    @Test func splitDrawsStayWithinTheLimit() {
        // 30 triangles over 90 vertices, at most 10 vertices a draw.
        let indices = (0 ..< 90).map { UInt32($0) }
        let draws = BatchGeometry.draws(indices[...], of: vertices(90), maximumVertices: 10)
        #expect(draws.count == 10)
        for draw in draws {
            #expect(draw.vertexCount <= 10)
            #expect(draw.indices.count == 9)
            #expect(draw.indices.allSatisfy { Int($0) < draw.vertexCount })
        }
        // Every vertex arrives once, in order.
        let xs = draws.flatMap { draw in stride(from: 0, to: draw.vertices.count, by: 8).map { draw.vertices[$0] } }
        #expect(xs == (0 ..< 90).map(Float.init))
    }

    @Test func indicesPastTheVerticesDrawNothing() {
        #expect(BatchGeometry.draws([0, 1, 5], of: vertices(3)).isEmpty)
        #expect(BatchGeometry.draws([], of: vertices(3)).isEmpty)
    }
}
