//
//  DynamicScene.swift
//  DynamicScene
//

/// swift-scene's engine in an AppRuntime guest (Contracts/Scenes.md):
/// `SceneView` shows a `SceneGraph` scene in a SwiftUI view, drawn with
/// OpenGL ES 2.0 on a `Surface` by `GLES2SceneBackend`, swift-scene's own
/// renderer; `Scene.named` makes scenes baked into the app's bundle.
/// `ScenePhysics`, over Physics3D, gives a scene its physics world and
/// nodes their bodies.
///
/// SwiftUI has a `Scene` too. Keep scenes in files that don't import
/// SwiftUI, or write `SceneGraph.Scene` and `SwiftUI.Scene`.
///
/// Embedded Swift wants each file to import the module whose members it
/// uses, even with DynamicScene imported: a guest file that writes
/// `SIMD3` math or `Ray` imports SceneCore, one that writes `Node` imports
/// SceneGraph, one that gives nodes bodies imports ScenePhysics, and one
/// that names keys or pointer phases (`.left`, `.up`) imports
/// DynamicGraphics.
@_exported import SceneArchive
@_exported import SceneCore
@_exported import SceneGraph
@_exported import ScenePhysics
