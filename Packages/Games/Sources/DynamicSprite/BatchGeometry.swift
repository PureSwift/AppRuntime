//
//  BatchGeometry.swift
//  DynamicSprite
//

import SpriteCore

/// One draw call's vertices and indices, as GL ES 2.0 takes them.
///
/// WebGL 1 has no `GL_UNSIGNED_INT` indices, so a batch's `UInt32` indices
/// are rebased against the lowest vertex they use, and a batch that spans
/// more vertices than `UInt16` reaches is split, a triangle at a time.
struct BatchGeometry: Equatable {

    /// Position xy, color rgba, texture coordinate uv, for each vertex.
    var vertices: [Float] = []

    var indices: [UInt16] = []

    static let floatsPerVertex = 8

    /// Bytes from one vertex to the next.
    static let stride = floatsPerVertex * MemoryLayout<Float>.size

    /// Where each attribute starts in a vertex, in bytes.
    static let colorOffset = 2 * MemoryLayout<Float>.size
    static let textureCoordinateOffset = 6 * MemoryLayout<Float>.size

    /// How many vertices one draw may use: every `UInt16` index.
    static let maximumVertices = Int(UInt16.max) + 1

    var vertexCount: Int { vertices.count / Self.floatsPerVertex }

    mutating func append(_ vertex: SpriteVertex) {
        vertices.append(vertex.position.x)
        vertices.append(vertex.position.y)
        vertices.append(vertex.color.red)
        vertices.append(vertex.color.green)
        vertices.append(vertex.color.blue)
        vertices.append(vertex.color.alpha)
        vertices.append(vertex.texCoord.x)
        vertices.append(vertex.texCoord.y)
    }

    /// The draws for a batch's indices into `vertices`, each vertex passed
    /// through `transform` first.
    static func draws(
        _ indices: ArraySlice<UInt32>,
        of vertices: [SpriteVertex],
        maximumVertices: Int = BatchGeometry.maximumVertices,
        transform: (SpriteVertex) -> SpriteVertex = { $0 }
    ) -> [BatchGeometry] {
        guard var low = indices.first else { return [] }
        var high = low
        for index in indices {
            low = min(low, index)
            high = max(high, index)
        }
        guard Int(high) < vertices.count else { return [] }
        if Int(high - low) < maximumVertices {
            var draw = BatchGeometry()
            draw.vertices.reserveCapacity(Int(high - low + 1) * floatsPerVertex)
            for index in Int(low) ... Int(high) {
                draw.append(transform(vertices[index]))
            }
            draw.indices.reserveCapacity(indices.count)
            for index in indices {
                draw.indices.append(UInt16(truncatingIfNeeded: index - low))
            }
            return [draw]
        }
        return split(indices, of: vertices, maximumVertices: maximumVertices, transform: transform)
    }

    /// Triangles into draws of at most `maximumVertices` vertices each, each
    /// vertex copied into the draws that use it.
    private static func split(
        _ indices: ArraySlice<UInt32>,
        of vertices: [SpriteVertex],
        maximumVertices: Int,
        transform: (SpriteVertex) -> SpriteVertex
    ) -> [BatchGeometry] {
        var draws: [BatchGeometry] = []
        var draw = BatchGeometry()
        var local: [UInt32: UInt16] = [:]
        var start = indices.startIndex
        while start + 2 < indices.endIndex {
            let triangle = indices[start ..< start + 3]
            start += 3
            var added = 0
            for index in triangle where local[index] == nil {
                added += 1
            }
            if draw.vertexCount + added > maximumVertices {
                draws.append(draw)
                draw = BatchGeometry()
                local.removeAll(keepingCapacity: true)
            }
            for index in triangle {
                if let existing = local[index] {
                    draw.indices.append(existing)
                } else {
                    let next = UInt16(truncatingIfNeeded: draw.vertexCount)
                    local[index] = next
                    draw.append(transform(vertices[Int(index)]))
                    draw.indices.append(next)
                }
            }
        }
        if !draw.indices.isEmpty {
            draws.append(draw)
        }
        return draws
    }
}
