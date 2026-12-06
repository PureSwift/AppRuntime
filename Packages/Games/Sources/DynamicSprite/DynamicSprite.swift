//
//  DynamicSprite.swift
//  DynamicSprite
//

/// swift-sprite's engine in an AppRuntime guest (Contracts/Sprites.md):
/// `SpriteView` shows a scene in a SwiftUI view, drawn with OpenGL ES 2.0 on
/// a `Surface` by `GLES2SpriteBackend`.
///
/// SwiftUI has a `Scene` too, so a file that imports both names each by
/// its alias: `SpriteScene` for the sprite one, `AppScene` for SwiftUI's.
///
/// ```swift
/// struct GameApp: App {
///     var body: some AppScene {
///         WindowGroup { SpriteView(scene: game) }
///     }
/// }
/// ```
///
/// Embedded Swift wants each file to import the module whose members it
/// uses, even with DynamicSprite imported: a guest file that writes `.red`
/// or `Vector2` imports SpriteCore, one that writes `Sprite` imports
/// SpriteGraph, and one that names keys or pointer phases (`.left`,
/// `.down`) imports DynamicGraphics.
@_exported import SpriteCore
@_exported import SpriteGraph
@_exported import SpritePhysics
import SpriteGraph
// Guest builds call the frontend `SwiftUI`; host builds of this package
// can't, since Apple's SDK has one.
#if canImport(DynamicSwiftUI)
import DynamicSwiftUI
#else
import SwiftUI
#endif

/// swift-sprite's `Scene`, named apart from SwiftUI's.
public typealias SpriteScene = SpriteGraph.Scene

#if canImport(DynamicSwiftUI)
/// SwiftUI's `Scene`, named apart from swift-sprite's.
public typealias AppScene = DynamicSwiftUI.Scene
#else
/// SwiftUI's `Scene`, named apart from swift-sprite's.
public typealias AppScene = SwiftUI.Scene
#endif
