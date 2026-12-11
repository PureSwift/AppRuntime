# Games

Games for AppRuntime guests: 2D with
[swift-sprite](https://github.com/PureSwift/swift-sprite)'s engine
(`Documentation/Contracts/Sprites.md`) and 3D with
[swift-scene](https://github.com/PureSwift/swift-scene)'s
(`Documentation/Contracts/Scenes.md`), in an Embedded Swift guest, drawing
with OpenGL ES 2.0 on a `Surface`.

A package of its own, as `Packages/RuntimeWasm` is: swift-sprite needs
macOS 15 and iOS 18. It depends on AppRuntime by path.

| Target | What |
|---|---|
| `DynamicSprite` | `SpriteView`, `SpriteInput`, the GLES 2 backend, `SpriteAssets` (`Texture.named`, `TextureAtlas.named`, tile maps, `BitmapFont.named`, SpriteKit scenes and action libraries), `BitmapFont.typeface`, `HostSceneAudio` (sound through `Audio`'s `AudioEngine`, with pan); re-exports `SpriteCore`, `SpriteGraph` and `SpritePhysics` |
| `DynamicScene` | `SceneView` (with an orbit camera and default lighting), `SceneEvents` and `ScenePointer` (rays into the scene and its hits), `GLES2SceneBackend` (swift-scene's `OpenGLRenderer` in its ES 2.0 dialect, over the guest's GL imports), `SceneAssets` and `Scene.named` (scenes baked by `scene-convert --baked`, with PNG textures); re-exports `SceneCore`, `SceneGraph` and `SceneArchive` |
| `GamePNG` | decodes PNG textures in the guest, for both |
| `BakedSprites` | the baked atlas (`.spriteatlas`), tile-map (`.spritemap`) and bitmap font (`.spritefont`) formats, read in the guest, and the names of baked `.sks` files (`.spritescene`, `.spritetileset`, `.spriteactions`, which swift-sprite's `SpriteScene` writes and reads) |
| `SpriteBaking`, `sprite-bake` | bakes a `Sprites` folder on the build machine, with swift-sprite's `SpriteFormats` |
| `ExampleSprites` | the example game, in `Examples/ExampleSprites` |
| `ExampleScene` | the 3D example, in `Examples/ExampleScene` |

## Sprites in a bundle

An app's `resources/Sprites` folder may hold `.atlas` folders of PNGs,
Aseprite and libGDX sheets, Tiled `.tmx` maps, BMFont `.fnt` fonts,
SpriteKit `.sks` scenes, tile sets and action libraries, and loose PNGs.
A `.sks` may use the folder's images and atlas regions, other `.sks`
scenes and tile sets, and `.fsh` shaders beside it; the bake fails if one
isn't there.
`Scripts/guest.py bundle` runs `sprite-bake` on it, so the bundle holds
packed pages, their indexes and the maps' sheets in its place. The app
loads them once, before it uses them:

```swift
SpriteAssets.shared.load { result in
    // then Texture.named("ship"), TextureAtlas.named("game"),
    // SpriteAssets.shared.tileMap(named: "level"), BitmapFont.named("pixel"),
    // try SpriteAssets.shared.scene(named: "sparks")
}
```

To bake by hand:

```bash
swift run --package-path Packages/Games sprite-bake Packages/Games/Examples/ExampleSprites/resources/Sprites /tmp/baked
```

## Scenes in a bundle

An app's `resources/Scenes` folder holds models (`.obj`, `.gltf`,
`.glb`, `.dae`, `.usd*`, `.ply`, `.stl`, `.3dm`, `.3dmf`, `.scn`) and the
textures they use. `Scripts/guest.py bundle` runs
`scene-convert --baked --strict` on each model at the folder's top, so
the bundle holds `name.scene` and its PNG textures in its place; a model
that doesn't convert, or a texture that isn't a PNG, fails the bundle.
The app loads them once:

```swift
SceneAssets.shared.load { result in
    // then SceneGraph.Scene.named("ship")
}
```

## The examples

`Examples/ExampleSprites`: a ship dodges falling rocks, moved by the
arrow keys or a pointer held down on the view. It has a tile-map
background, a camera that follows, physics contacts, a score in a host
font, "PAUSED" in a baked pixel font (swift-sprite's debug font as a
BMFont, which `PixelFontTests` checks and can write again), sparks from
a SpriteKit particle file (`sparks.sks`, which
`Scripts/make-example-sparks.swift` writes on macOS) and a sound on each
hit. Bundle it for wasm, from the
repository's root:

```bash
Scripts/guest.py bundle --package Packages/Games --manifest Packages/Games/Examples/ExampleSprites/App.swift --target wasm32 --output Packages/Games/.build/guest/bundles
```

`Examples/ExampleScene`: a textured ship (`resources/Scenes/ship.obj`,
baked when bundled) turns over a floor ringed by crates, with an orbit
camera. The crates are bodies in the scene's physics world (ScenePhysics,
over Physics3D): a tap on one throws it up, turning, and it falls back. A
tap on the ship pulses it, and the count shows under the view. Bundle it the same way, with
`--manifest Packages/Games/Examples/ExampleScene/App.swift`.

There's no wasm Swift SDK in Xcode's toolchain: build in the Linux image,
with the swift.org SDK mounted.

```bash
docker run --rm -v "$PWD:/src" -v "$HOME/Library/org.swift.swiftpm/swift-sdks:/tmp/.swiftpm/swift-sdks:ro" -w /src -e HOME=/tmp linuxappruntime-dev:latest python3 Scripts/guest.py bundle --package Packages/Games --manifest Packages/Games/Examples/ExampleSprites/App.swift --target wasm32 --output Packages/Games/.build/guest/bundles
```

## Tests

```bash
swift test --package-path Packages/Games
```

- `DynamicSpriteTests`: the backend against a GL that writes down its
  calls (`Tests/CFakeGL`, generated by `Scripts/gles2.py`), input, the
  view's frames, baking, sound and host fonts over stand-ins.
- `DynamicSceneTests`: baked scenes and their textures, rays, hits and
  the orbit camera, and frames drawn through the same GL.
- `ExampleSpritesTests`: the game on the host, with its sprites baked
  from the example's folder.
- `ExampleSceneTests`: the 3D example on the host, with its ship baked
  from the example's folder: the turn, taps and pulses.

The GL's log is global, and the test targets may share a process: a suite
that draws through it takes the `.fakeGL` trait (`Tests/FakeGLAccess`), so
one test at a time does.

With the bundle above built, `Packages/RuntimeWasm`'s
`ExampleSpritesWasmTests` runs the game's App.wasm under WasmKit; it's
skipped without it.

```bash
swift test --package-path Packages/RuntimeWasm --filter exampleSpritesInWasmMode
```

`ExampleSceneWasmTests` does the same for the 3D example
(`--filter exampleSceneInWasmMode`).

`Packages/LinkedSlice` links the game into a host, as its sealed macOS
slice or its App.wasm through wasm2c.

Xcode's toolchain has no Embedded Swift standard library for macOS, so
the macOS slice needs the swift.org toolchain (6.4.2, from swift.org's
macOS installer), selected for `guest.py` with `TOOLCHAINS`:

```bash
export TOOLCHAINS=$(plutil -extract CFBundleIdentifier raw ~/Library/Developer/Toolchains/swift-latest.xctoolchain/Info.plist)
```

```bash
python3 Scripts/guest.py slice --package Packages/Games --product ExampleSprites --target macos
```

```bash
APPRUNTIME_LINKED_PRODUCT=ExampleSprites APPRUNTIME_LINKED_PACKAGE=Packages/Games swift test --package-path Packages/LinkedSlice
```

Through wasm2c instead:

```bash
python3 Scripts/wasm2c-shim.py build --wasm Packages/Games/.build/guest/ExampleSprites/wasm32/App.wasm --output Packages/Games/.build/guest/ExampleSprites/wasm2c
```

```bash
APPRUNTIME_LINKED_PRODUCT=ExampleSprites APPRUNTIME_LINKED_PACKAGE=Packages/Games APPRUNTIME_LINKED_ENGINE=wasm2c swift test --package-path Packages/LinkedSlice
```

On Mesa's software renderer, in Docker, from the Linux slice and through
wasm2c, with the pixels checked:

```bash
GL_MESA_IMAGE=linuxappruntime-dev:latest GL_MESA_TOOLS_IMAGE=linuxappruntime-dev:latest Scripts/test-gl-mesa.sh --product ExampleSprites
```

Each command takes `ExampleScene` in place of `ExampleSprites` too. Mesa
compares a frame with `Scripts/hosts/<product>-frame2.png`;
`GL_MESA_UPDATE_REFERENCE=1` writes it again.

## Embedded Swift

- swift-sprite's classes are `@export(interface)` (swift-sprite #73).
  With Embedded Swift 6.4.2 an app that imports a class otherwise makes
  its own copy of the class's metadata: casts in the module's code fail
  for objects the app made, and the vtables it emits leave out methods
  only the module calls.
- swift-scene's components that apps set (`LocalTransform`, `Parent`,
  `Visibility`, `PhysicsBodyComponent`) are `@export(interface)`
  (swift-scene #90). Otherwise each module has its own metadata for the
  struct, so `ObjectIdentifier(T.self)` differs and the store keeps two
  boxes for one component: a node's transform reads back as the default.
- `SpriteGraph` is main-actor isolated on hosted builds and has no
  actors in Embedded. Make a scene from a SwiftUI `App`'s `init` with
  `onSceneActor { }`.
- A file that imports SwiftUI and the engine names `SpriteGraph.Label`,
  `SpriteGraph.Scene` and `SpriteCore.Color` in full.
- Embedded Swift can't print an error: the example switches over
  `SpriteAssets.Error` to say which file it was.
