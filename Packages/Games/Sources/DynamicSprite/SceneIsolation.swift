//
//  SceneIsolation.swift
//  DynamicSprite
//

/// Runs code that touches nodes and scenes from a view, an app's `init`, or
/// another nonisolated place, the same way in guests and in host builds.
///
/// ```swift
/// let game = onSceneActor { Game(size: Vector2(640, 480)) }
/// ```
///
/// Host builds of SpriteGraph, which tests use, put nodes and scenes on the
/// main actor, while DynamicSwiftUI's views and a surface's delegate are
/// nonisolated. An app's code runs on the main thread, so this asserts that
/// and runs `body` there. Guests build SpriteGraph nonisolated, and Embedded
/// Swift has no main actor: there it just runs `body`.
#if $Embedded
@inline(__always)
public func onSceneActor<T>(_ body: () throws -> T) rethrows -> T {
    try body()
}

/// A closure that may touch nodes and scenes: on the main actor in host
/// builds, a plain closure in guests.
public typealias SceneAction<Value> = (Value) -> Void
#else
@inline(__always)
public func onSceneActor<T: Sendable>(_ body: @MainActor () throws -> T) rethrows -> T {
    try MainActor.assumeIsolated(body)
}

/// A closure that may touch nodes and scenes: on the main actor in host
/// builds, a plain closure in guests.
public typealias SceneAction<Value> = @MainActor (Value) -> Void
#endif
