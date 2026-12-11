// swift-tools-version: 6.4
import PackageDescription

/// Games for AppRuntime's guests: swift-sprite's engine in a SwiftUI view,
/// drawn with OpenGL ES 2.0 on a `Surface` (Documentation/Contracts/Sprites.md).
///
/// `DynamicSprite` builds as full Swift for host tests and as Embedded Swift
/// in guest slices (`Scripts/guest.py slice --package Packages/Games`).
let package = Package(
    name: "Games",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(name: "DynamicSprite", targets: ["DynamicSprite"]),
        // swift-scene's 3D engine in a SwiftUI view (Contracts/Scenes.md).
        .library(name: "DynamicScene", targets: ["DynamicScene"]),
        // Bakes an app's Sprites folder on the build machine; guest.py
        // bundle runs it.
        .executable(name: "sprite-bake", targets: ["sprite-bake"]),
        // The example game, a guest app: Examples/ExampleSprites/App.swift.
        .library(name: "ExampleSprites", type: .static, targets: ["ExampleSprites"]),
        // The example 3D scene, a guest app: Examples/ExampleScene/App.swift.
        .library(name: "ExampleScene", type: .static, targets: ["ExampleScene"]),
    ],
    dependencies: [
        .package(name: "AppRuntime", path: "../.."),
        .package(url: "https://github.com/PureSwift/swift-sprite.git", branch: "master"),
        // Guests decode PNGs with its pure-Swift inflate: guest.py turns
        // the SystemZlib trait off. swift-scene asks for its master branch,
        // which this resolves to.
        .package(url: "https://github.com/PureSwift/swift-png.git", from: "0.2.1", traits: []),
        .package(url: "https://github.com/PureSwift/swift-scene.git", branch: "master"),
        .package(url: "https://github.com/PureSwift/swift-math.git", branch: "master"),
    ],
    targets: [
        .target(
            name: "DynamicSprite",
            dependencies: [
                .product(name: "SpriteCore", package: "swift-sprite"),
                .product(name: "SpriteGraph", package: "swift-sprite"),
                .product(name: "SpritePhysics", package: "swift-sprite"),
                .product(name: "SpriteScene", package: "swift-sprite"),
                .product(name: "SpriteGLSL", package: "swift-sprite"),
                "GamePNG",
                "BakedSprites",
                .product(name: "DynamicRuntime", package: "AppRuntime"),
                .product(name: "DynamicGraphics", package: "AppRuntime"),
                .product(name: "DynamicSwiftUI", package: "AppRuntime"),
                .product(name: "DynamicFiles", package: "AppRuntime"),
                .product(name: "DynamicAudio", package: "AppRuntime"),
                .product(name: "DynamicFonts", package: "AppRuntime"),
            ]
        ),
        // Decodes PNG textures in the guest, for DynamicSprite and
        // DynamicScene.
        .target(
            name: "GamePNG",
            dependencies: [.product(name: "PNG", package: "swift-png")]
        ),
        .target(
            name: "DynamicScene",
            dependencies: [
                .product(name: "SceneCore", package: "swift-scene"),
                .product(name: "SceneGraph", package: "swift-scene"),
                .product(name: "SceneGL", package: "swift-scene"),
                .product(name: "SceneArchive", package: "swift-scene"),
                .product(name: "ScenePhysics", package: "swift-scene"),
                .product(name: "SwiftMath", package: "swift-math"),
                "GamePNG",
                .product(name: "CGLES2", package: "AppRuntime"),
                .product(name: "DynamicRuntime", package: "AppRuntime"),
                .product(name: "DynamicGraphics", package: "AppRuntime"),
                .product(name: "DynamicSwiftUI", package: "AppRuntime"),
                .product(name: "DynamicFiles", package: "AppRuntime"),
            ]
        ),
        // The baked atlas and tile map indexes, which sprite-bake writes
        // and guests read.
        .target(
            name: "BakedSprites",
            dependencies: [
                .product(name: "SpriteCore", package: "swift-sprite"),
                .product(name: "SpriteGraph", package: "swift-sprite"),
            ]
        ),
        // Host-only: SpriteFormats reads XML and JSON with Foundation.
        .target(
            name: "SpriteBaking",
            dependencies: [
                "BakedSprites",
                .product(name: "SpriteCore", package: "swift-sprite"),
                .product(name: "SpriteFormats", package: "swift-sprite"),
                .product(name: "SpriteScene", package: "swift-sprite"),
                .product(name: "PNG", package: "swift-png"),
            ]
        ),
        .executableTarget(
            name: "sprite-bake",
            dependencies: ["SpriteBaking"]
        ),
        .target(
            name: "ExampleSprites",
            dependencies: [
                "DynamicSprite",
                .product(name: "DynamicRuntime", package: "AppRuntime"),
                .product(name: "DynamicGraphics", package: "AppRuntime"),
                .product(name: "DynamicSwiftUI", package: "AppRuntime"),
                .product(name: "DynamicFonts", package: "AppRuntime"),
            ],
            path: "Examples/ExampleSprites",
            // The manifest and the bundle's resources are guest.py's.
            exclude: ["App.swift", "resources"]
        ),
        .target(
            name: "ExampleScene",
            dependencies: [
                "DynamicScene",
                .product(name: "SwiftMath", package: "swift-math"),
                .product(name: "DynamicRuntime", package: "AppRuntime"),
                .product(name: "DynamicGraphics", package: "AppRuntime"),
                .product(name: "DynamicSwiftUI", package: "AppRuntime"),
            ],
            path: "Examples/ExampleScene",
            // The manifest and the bundle's resources are guest.py's.
            exclude: ["App.swift", "resources"]
        ),
        // Generated by Scripts/gles2.py: every gl* function, writing down
        // what it's asked, so the tests can check the backend's calls.
        .target(
            name: "CFakeGL",
            dependencies: [.product(name: "CGLES2", package: "AppRuntime")],
            path: "Tests/CFakeGL"
        ),
        // One suite at a time draws through the fake GL, whose log is
        // global: every test target runs in one process.
        .target(
            name: "FakeGLAccess",
            path: "Tests/FakeGLAccess"
        ),
        .testTarget(
            name: "DynamicSpriteTests",
            dependencies: [
                "DynamicSprite",
                "CFakeGL",
                "FakeGLAccess",
                "BakedSprites",
                "SpriteBaking",
                .product(name: "SpriteFormats", package: "swift-sprite"),
                .product(name: "DynamicGraphics", package: "AppRuntime"),
                .product(name: "DynamicSwiftUI", package: "AppRuntime"),
                .product(name: "DynamicAudio", package: "AppRuntime"),
                // The audio host, over a platform the tests stand in for.
                .product(name: "RuntimeAudio", package: "AppRuntime"),
                // The runtime's rt_* functions, which a host gives a slice.
                .product(name: "RuntimeNative", package: "AppRuntime"),
            ],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "DynamicSceneTests",
            dependencies: [
                "DynamicScene",
                "CFakeGL",
                "FakeGLAccess",
                .product(name: "SceneFormats", package: "swift-scene"),
                .product(name: "DynamicGraphics", package: "AppRuntime"),
                .product(name: "DynamicSwiftUI", package: "AppRuntime"),
                // The runtime's rt_* functions, which a host gives a slice.
                .product(name: "RuntimeNative", package: "AppRuntime"),
            ]
        ),
        .testTarget(
            name: "ExampleSpritesTests",
            dependencies: [
                "ExampleSprites",
                "DynamicSprite",
                "SpriteBaking",
                // DynamicSprite calls GL: this one draws nothing.
                "CFakeGL",
                .product(name: "DynamicFonts", package: "AppRuntime"),
                .product(name: "RuntimeNative", package: "AppRuntime"),
            ]
        ),
        .testTarget(
            name: "ExampleSceneTests",
            dependencies: [
                "ExampleScene",
                "DynamicScene",
                // Decodes the example's OBJ, as scene-convert does.
                .product(name: "SceneFormats", package: "swift-scene"),
                // DynamicScene refers to GL: this one draws nothing.
                "CFakeGL",
                .product(name: "RuntimeNative", package: "AppRuntime"),
            ]
        ),
    ]
)
