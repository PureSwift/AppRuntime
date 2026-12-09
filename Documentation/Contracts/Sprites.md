# Sprites

**Status:** built. Approved as a design on 2026-12-02; swift-sprite's
side ([What swift-sprite needs](#what-swift-sprite-needs)) and
`Packages/Games`, with `DynamicSprite` and the example game, are done.
What changed against the design while building is in
[Changed while building](#changed-while-building), and what was decided
is at the end. `Scenes.md` is the 3D twin and shares the rules in
[How it runs](#how-it-runs).

Module `DynamicSprite`: 2D games in Embedded Swift, with
[swift-sprite](https://github.com/PureSwift/swift-sprite)'s own API:
`Scene`, `Node`, `Sprite`, `Label`, `ShapeNode`, `TileMap`,
`ParticleEmitter`, `Action`, `PhysicsBody` and the rest, as swift-sprite
has designed them. The engine runs in the guest and draws on a `Surface`
(`Graphics.md`) with OpenGL ES 2.0. A SwiftUI `SpriteView` shows a scene.

It isn't SpriteKit's API. swift-sprite is SpriteKit's model, prefix-free
and Swift-first (`Vector2`, `Duration`, value-type actions, result
builders), and an app written for it runs the same in a guest, in an SDL
app on Linux, and in swift-sprite's own tests.

| Piece | Where it runs | iOS / macOS | Android | Linux | Browser |
|---|---|---|---|---|---|
| Scene tree, actions, physics, particles, tile maps, constraints | guest | the same Swift | the same | the same | the same |
| Drawing | guest, GL calls on `Surface` | EAGL / GL 2.1 (Darwin host) | EGL | EGL | WebGL 1 |
| Glyphs and shaping, for `Label` | host, through `DynamicFonts` (`Fonts.md`) | Core Text | `Typeface` + `Canvas` | FreeType + HarfBuzz | `OffscreenCanvas` |
| `AudioNode` and sound actions | host, through `Audio` | AVFoundation | `SoundPool` / AAudio | SDL_mixer or PipeWire | Web Audio |

`DynamicSprite` adds to swift-sprite only what joins it to AppRuntime:
`SpriteView`, `SpriteInput` (input in scene coordinates), the GLES 2
render backend, textures and atlases from the bundle,
`BitmapFont.typeface(_:)` (a `BitmapFont` and `TextShaper` over
`DynamicFonts`), and `HostSceneAudio` (a `SceneAudioOutput` the host
plays). It has no contract of its own.

## What shapes it

- **The engine is the guest's.** A frame runs the app's code throughout:
  `update(_:)`, actions and their blocks, physics and its contacts,
  constraints. If the host ran the scene, every frame would cross the
  boundary many times, with every node's state. In the guest a frame is
  one call in (the `Surface`'s `frame`) and the GL calls out, which
  swift-sprite's batching keeps to a few dozen.
- **One engine everywhere.** The same Swift draws the same scene on every
  host, and swift-sprite's tests already hold it to SpriteKit's numbers
  and pixels.
- **swift-sprite's own API, unwrapped.** Nothing is renamed or wrapped:
  the guest has swift-sprite's types themselves. swift-sprite's extension
  points are where AppRuntime plugs in: `SpriteRenderBackend` for
  drawing, `TextShaper` and `BitmapFont` for text, `SceneAudioOutput` for
  sound. No wrapper layer to keep in step, and one object per node.
- **swift-sprite builds Embedded.** `SpriteCore`, `Physics2D`,
  `SpritePhysics` and `SpriteGraph`, over swift-math's `SwiftMath`,
  build with Embedded Swift for wasm32, Linux and bare metal, checked in
  its CI
  ([What swift-sprite needs](#what-swift-sprite-needs)).
- **GL ES 2.0 under WebGL 1 rules** is the one graphics API every host
  has, because `Surface` needs it. swift-sprite's renderers are SDL's GPU
  renderer and GL 3.3; this adds one over `CGLES2`.
- **What only a host can do stays in the host:** fonts and their shaping,
  and mixing sound. A guest can't link FreeType, HarfBuzz or a sound
  device (§7.5). The host does here what `SpriteText` and `SpriteAudio` do
  in an SDL app, behind the same protocols.

## For a guest

```swift
// Game.swift: the game, which doesn't import SwiftUI.
import DynamicSprite

final class Game: Scene {

    let ship = Sprite(texture: Texture.named("ship"))

    let score = Label(text: "0", font: .typeface(Typeface.named("Avenir Next", size: 32)), fontSize: 32)

    var points = 0

    override func didMove(toViewOfSize viewSize: Vector2) {
        physicsWorld.gravity = Vector2(0, -400)   // pixels a second, squared
        ship.position = Vector2(size.x / 2, 80)
        ship.physicsBody = PhysicsBody(circleOfRadius: 20)
        score.position = Vector2(size.x / 2, size.y - 40)
        addChildren {
            ship
            score
        }
        run(.repeatForever(.sequence([
            .run { [unowned self] in self.spawnRock() },
            .wait(for: .milliseconds(800)),
        ])))
    }

    override func update(_ deltaTime: Duration) {
        // once a frame, before actions
    }

    func pointerMoved(to location: Vector2) {
        ship.run(.move(to: Vector2(location.x, ship.position.y), duration: .milliseconds(100)))
    }
}
```

```swift
// ContentView.swift
import SwiftUI
import DynamicSprite

struct ContentView: View {

    @State var game = Game(size: [390, 844])

    var body: some View {
        SpriteView(scene: game, debugOptions: [.showsFPS])
            .onScenePointer { event in
                if event.phase == .moved { game.pointerMoved(to: event.location) }
            }
            .ignoresSafeArea()
    }
}
```

Method names in this sketch follow swift-sprite where it has them; where
swift-sprite has no hook yet (`didMove(toViewOfSize:)`), the design adds one
upstream ([What swift-sprite needs](#what-swift-sprite-needs)).

### Names that SwiftUI also has

Every guest imports SwiftUI, and swift-sprite has some of its names:
`Scene`, `Label`, `Color`, `Shader`. Swift reports a name as ambiguous only
where a file imports both and uses it unqualified. So:

- **Keep the game in files that don't import SwiftUI,** as above. There
  swift-sprite's names are plain.
- **In a file that imports both,** write `SpriteGraph.Scene`,
  `SpriteCore.Color`, or SwiftUI's `SwiftUI.Label`. `SpriteView` and the
  modifiers below need no such names.

Nothing is renamed to avoid this: the names are swift-sprite's, and an app
for an SDL host uses the same ones.

### Input

`SpriteView`'s pointers and keys come from its `Surface`, as
`SurfaceEvents` has them, with each location converted into the scene's
space by its `scaleMode`, `anchorPoint` and `camera`:

```swift
SpriteView(scene: game)
    .onScenePointer { event in        // SpriteEvents.Pointer
        let node = game.atPoint(event.location)
        // event.phase, event.kind (touch, mouse, pen), event.buttons, event.id
    }
    .onSceneKey { event in            // DynamicGraphics' KeyEvent
        if event.code == .space { game.jump() }
    }
```

`SpriteEvents`, the object behind them, also keeps what's held down
(`isPressed(_:)`, `pointers`), for a game that reads its input in
`update(_:)` rather than in callbacks. Game controllers are
`GameController.md`'s.

swift-sprite has no per-node touch callbacks, and this adds none: input
goes to the app, which asks the scene what's there (`atPoint`,
`nodes(at:)`).

### Text

A `Label` draws from a `BitmapFont`: a glyph atlas, with a `TextShaper`
that places glyphs. Fonts are their own module, `DynamicFonts`
(`Fonts.md`), which sprites, 3D scenes and drawing share.
`BitmapFont.typeface(_:)` adapts a `DynamicFonts` `Typeface` to
swift-sprite, as `SpriteText`'s `RasterizedFont` adapts FreeType:

- The atlas starts with the face's glyphs for printable ASCII and
  Latin-1, from one `rasterize` call, uploaded as a texture.
- The shaper is the face's `shape`. Glyphs a line needs that the atlas
  doesn't have (another script, a ligature, a fallback face's) are
  rasterized and added, and the texture is updated.
- Shaped lines are cached by their text, so a label that doesn't change
  doesn't call the host.
- The face's scale is the `Surface`'s, so text is rasterized at the
  pixels it's drawn at.

Fonts in the bundle's `Fonts` folder are the host's to register
(`Fonts.md`). Bitmap fonts the app ships and swift-sprite's debug font
need no host. A BMFont `.fnt` (text, XML or binary) in the `Sprites`
folder is baked with the sprites, its pages into one image, and
`BitmapFont.named("name")` gives it once they're loaded.

### Sound

`HostSceneAudio`, set as the scene's `audioOutput`, plays the scene's
`AudioNode`s and sound actions from files in the bundle through `Audio`
(`Audio.md`): one `AudioEngine`, each file loaded once and kept, and a
voice for each start of a node, which plays once its file has loaded.
Volume, pan and rate follow the node each frame; positional sound gets
quieter with distance and pans by its place beside the listener. Without
the host's audio it's silent.

### Assets

- **Textures:** `Texture.named(_:)` reads a PNG from the bundle, decoded
  in the guest by swift-png with its pure-Swift inflate (no system zlib).
- **Atlases:** a `.atlas` folder, an Aseprite sheet or a libGDX atlas is
  packed at build time by `Scripts/build-bundle.sh` with `SpriteFormats`, into one
  PNG and a small binary index the guest reads with PureSwift's
  swift-binary-parsing, as swift-scene reads its baked scenes
  (`Scenes.md`). `TextureAtlas.named(_:)` reads it.
- **Tile maps:** Tiled `.tmx` files are baked the same way, into what
  `TileMap` and `TileSet` hold.
- **SpriteKit `.sks` files:** a scene or node, a tile-set archive or an
  action library made in Xcode's editors is baked with swift-sprite's
  `SpriteScene` (departure 5). `SpriteAssets.shared.scene(named:)` makes
  its nodes in the guest with the same `makeNode` a host runs, and
  `actions(named:)` gives a library's actions. Images the file holds
  become PNGs beside it, `.fsh` shaders are put in it, and an image,
  atlas region, referenced scene or tile set that isn't in the folder
  fails the bake. Labels use a baked BMFont of their font's name, or the
  host's font; sound actions play `Sounds/<name>` from the bundle.

`SpriteFormats` reads these with Foundation, which the build machine has
and a guest doesn't. Baking keeps Foundation out of the guest.

## How it runs

### The view

`SpriteView(scene:isPaused:preferredFramesPerSecond:debugOptions:)` makes
its `Surface` (`SurfaceProxy.make`) the first time it's shown, keeps it
while the view is on screen, and puts its `GLSurface` in the render IR.
No new node type: a host that draws `ExampleGL` draws a sprite scene.

### A frame

The `Surface`'s `frame(_:)` call:

1. Input that arrived since the last frame goes to the view's handlers.
2. `scene.present(on: backend, deltaTime:)`: swift-sprite's loop,
   `update`, actions, physics with contacts, constraints, then the frame,
   batched and drawn.
3. Audio voices are handed to `audioOutput`.

A view that's paused or off screen gets no frames, as a `Surface` gets
none. `preferredFramesPerSecond` asks the host for that rate.

### The GLES 2 backend

`GLES2SpriteBackend`, a `SpriteRenderBackend` over `CGLES2`, in
`DynamicSprite`:

- One dynamic vertex buffer and one index buffer, refilled each frame;
  one draw call per batch of the same texture, blend mode and shader.
- swift-sprite's shaders in GLSL ES 1.00: plain, colorized, distance-field
  text, lit sprites with normal maps and shadows, filters, and the app's
  `Shader`s, which are already GLSL ES-shaped (`u_texture`,
  `v_tex_coord`).
- Effect nodes, scene shaders and `makeTexture(rendering:)` draw into
  framebuffer objects. Crop masks use the stencil buffer, which a
  `Surface` has.
- Textures that aren't a power of two are clamped and not mipmapped, per
  WebGL 1.
- After `contextLost`, textures and buffers are made again from the
  pixels the engine keeps, before the next frame draws.

### No contract of its own

Drawing, input and timing are `Surface`'s, fonts are `DynamicFonts`', and
sound is `Audio`'s, so `DynamicSprite` declares no contract and needs no
host module.

## Packages

| Module | Package | Embedded | What |
|---|---|---|---|
| `DynamicSprite` | `Packages/Games` | yes | re-exports `SpriteCore`, `SpriteGraph` and `SpritePhysics`; `SpriteView`, `SpriteInput`, `GLES2SpriteBackend`, `SpriteAssets` with `Texture.named` and `TextureAtlas.named`, `BitmapFont.typeface`, `HostSceneAudio` |
| `BakedSprites`, `SpriteBaking`, `sprite-bake` | `Packages/Games` | yes / build machine | the baked atlas and tile-map formats, and the tool `guest.py bundle` runs to write them |
| `DynamicFonts`, `RuntimeFonts` | the main package, beside the other contracts | yes / host | fonts, shaping, glyph images and outlines (`Fonts.md`) |
| `SpriteCore`, `SpriteGraph`, `SpritePhysics` | swift-sprite | yes, after the changes below | the engine |
| `Physics2D` | swift-sprite, new | yes | Box2D v3 ported to Swift, under `SpritePhysics` ([Physics in Swift](#physics-in-swift)) |

**A package of its own,** as `Packages/RuntimeWasm` is: swift-sprite
needs macOS 15 and iOS 18, and this package supports macOS 12 and iOS 15.
`Packages/Games` depends on this one by path, and on swift-sprite and
swift-scene (`Scenes.md`).

### What swift-sprite needs

Upstream changes, each its own pull request, none of which changes what
swift-sprite does on its current platforms. All are done:

1. **Physics in Swift.** `SpritePhysics` moved from the C Box2D to
   `Physics2D`, a port of it ([Physics in Swift](#physics-in-swift)):
   swift-sprite #61 to #64.
2. **`SpriteCore`, `SpritePhysics` and `SpriteGraph` build Embedded**
   (#60, #65, #67), with `SpriteMath`'s elementary functions (#59) in
   place of the C library's. Those moved to their own package,
   [swift-math](https://github.com/PureSwift/swift-math)'s `SwiftMath`
   (#79), which swift-scene uses as well. `Scripts/build-embedded.sh`
   builds them, and CI runs it, for wasm32, Linux and armv7 and x86_64
   bare metal (#66, #68).
   - **The main actor:** Embedded Swift has none, so `SpriteGraph` no
     longer writes `@MainActor`: it's the module's default isolation
     (`.defaultIsolation(MainActor.self)`), which other builds keep and
     an Embedded build leaves out. Its public API is the same.
   - **No `Regex`:** an Embedded build matches node-name patterns with a
     small matcher of the ICU syntax names use, tested against `Regex`.
   - **No run-time conformance lookups:** a warp action finds `Sprite`
     and `EffectNode` by class.
   - `runAndWait`, an `async` method, and action tracing are left out of
     an Embedded build.
3. **No weak references,** which Embedded Swift lacks. A node keeps a
   lifetime that it marks when it's freed, and its parent, a scene's
   listener, an emitter's target and a constraint's reference node read
   it, so they turn `nil` as weak ones do. A freed node lets go of its
   physics body.
4. **Nothing in `SpriteGraph` needs SDL or FFmpeg.** `AudioNode` and
   `VideoNode` talk through `SceneAudioOutput` and `SceneVideoOutput`.
5. **A hook for being shown** (#68): `Scene.didMove(toViewOfSize:)` and
   `willMoveFromView()`, called through `moveToView(ofSize:)` and
   `moveFromView()` by whatever presents the scene (an SDL window, a
   `SpriteView`), with the size it's shown at. A `.resizeFill` scene has
   that size before it hears. It names no view type, so `SpriteGraph`
   stays free of any toolkit.

### Physics in Swift

`SpritePhysics` is a Swift API over Box2D v3's C library, found by
pkg-config. A guest can't link it, and compiling its C into every slice
fights the slice rules: a slice is built freestanding, without a libc's
headers, and may leave undefined only `rt_*`, `gl*` and a small libc set
(§7.5). Box2D's C includes `<math.h>`, `<stdlib.h>` and `<assert.h>`,
and would need shims and a C build for each target, iOS 6's armv7
among them.

So Box2D is ported to Swift, as `Physics2D`, in swift-sprite:

- **A faithful port of Box2D v3** (MIT, its notice kept): the soft-step
  solver, graph coloring, the dynamic tree broad phase, manifolds, GJK
  distance, time of impact, joints, islands and sleeping, sensors and
  events. Same algorithms, same constants, the same order of operations,
  so a world steps as Box2D's does.
- **`SpritePhysics` keeps its API.** No Box2D type is public in it today,
  so apps don't change; what's under `PhysicsWorld`, `PhysicsBody`,
  `PhysicsShape` and the joints does.
- **Box2D's shape of data, in Swift.** Bodies, shapes and contacts are
  structs in arrays named by index and generation, as Box2D's ids are,
  so the hot loops have no reference counting. Buffers are
  `UnsafeMutableBufferPointer`s owned by the world where it's measured to
  matter.
- **One thread.** Box2D's task callbacks are left out; a guest has one
  executor.
- **Wide solving with Swift's SIMD types,** where Box2D uses AVX2, SSE2
  or NEON: `SIMD4<Float>` lanes, which become wasm `simd128` when the
  guest is built with it, and scalar code otherwise.
- **Checked against Box2D.** On macOS and Linux the C library stays as a
  test oracle: the port's tests step the same worlds in both and compare
  positions, velocities, contacts and sleep, frame by frame, as
  swift-sprite's tests compare with SpriteKit. Box2D's own unit tests and
  samples are ported as the first cases.
- **Measured.** A benchmark of Box2D's own (the pyramid, many falling
  shapes, joint grids) runs in both, natively and under WasmKit and
  wasm2c, with the guest's `-Osize`. Its numbers go in `Implementation.md`.

Once the port matches, `CBox2D` leaves swift-sprite's library targets and
stays only in its tests.

**Where it stands.** The port steps worlds the same as Box2D 3.2, bit
for bit, in its tests against the C library, which is now only in
swift-sprite's tests. Box2D's 8-wide AVX2 solver isn't ported; the
4-wide one runs on every target. Box2D's seven benchmark scenes end in
the same state as Box2D natively, under wasm2c and under WasmKit
(`Implementation.md` §4, "Physics2D benchmark"). Natively, Physics2D takes
1.05 to 2.2 times as long as Box2D. A guest's `-Osize` adds 4 to 35%.
wasm2c then takes about twice as long again, and WasmKit 8 to 14 times as
long as native.

## Not in this design

- **`VideoNode`.** Video is `DynamicMedia`'s `VideoPlayer`, beside the
  scene. A `SceneVideoOutput` over it would copy every frame into the
  guest.
- **Metal, and GL ES 3 / WebGL 2.** One backend, on what `Surface` has.
- **SpriteKit's API.** swift-sprite's is the one; a SpriteKit layer could
  sit on it later, but isn't planned.
- **Game Center, haptics and controllers** are other contracts.

## Alternatives weighed

- **SpriteKit's API, with `SK` classes wrapping swift-sprite's nodes.**
  Turned down in review on 2026-12-02: two objects per node and a layer
  to keep in step, for an API the Swift-first one already covers.
- **The host draws, with SpriteKit on Apple platforms** and swift-sprite
  elsewhere, the tree in the render IR as `Map`'s content is: the tree's
  state and the app's callbacks would cross every frame, and there would
  be two engines that differ.
- **Renaming swift-sprite's types that SwiftUI has** (`Scene`, `Label`):
  the app would then differ from one for an SDL host. Qualifying in the
  few files that import both is enough.
- **A GL ES 3 / WebGL 2 `Surface` first:** easier shaders and no
  power-of-two rules, but every host's `Surface` changes first. GL ES 2
  is enough for sprites.

## Example and tests

`Packages/Games/Examples/ExampleSprites`: a small game. A ship moved by
a pointer or the arrow keys, rocks spawned by actions and falling under
gravity, physics contacts, a score in a host font, a sound on each hit,
a particle emitter, a tile-map background twice the view's width, and a
camera that follows the ship. Its `resources/Sprites` holds an `.atlas`
folder, a tile sheet and a Tiled `.tmx`, baked as it's bundled
(`Packages/Games/README.md`).

- **`DynamicSpriteTests`:** the GLES 2 backend's draw calls per batch,
  index rebasing and splitting, the blend table and the shader sources,
  against a GL that writes down its calls (`CFakeGL`, generated by
  `Scripts/gles2.py`); a lost context uploading again; pointer
  locations in scene space for each scale mode, an anchor and a camera;
  `SpriteInput`'s state; `SpriteView`'s frames over a stand-in surface;
  baked atlases and tile maps read back equal to what `SpriteFormats`
  decodes, and damaged ones refused; `HostSceneAudio` over stand-in
  sounds, and through a real `AudioEngine` and `RuntimeAudio` over a
  recording platform: a start before its file loads, a file loaded once,
  volume, pan and rate following the node, endings, loops, pausing,
  restarting, leaving before the load, and a file that doesn't load; `BitmapFont.typeface` over a stand-in `FontFace`.
- **`ExampleSpritesTests`:** the game itself on the host, its sprites
  baked from the example's folder, a stand-in font and stand-in sounds:
  the first rock hits the ship (a sound, sparks, the label's text), the
  keys and a pointer move the ship and the camera, and dodged rocks
  count.
- **`ExampleSpritesWasmTests`** (`Packages/RuntimeWasm`): the bundled
  App.wasm under WasmKit, its GL calls going through the GL shim to the
  same recording GL. The sprites load from the bundle, the first frame
  uploads the atlas, the map's sheet and the font's atlas and draws, the
  first rock's hit loads `Sounds/hit.wav` through the audio host and
  plays one voice of it, with a pan, a held
  pointer dodges, pausing keeps the score and still draws, and a lost
  context uploads the textures again.

- **`LinkedExampleSpritesTests`** (`Packages/LinkedSlice`, with
  `APPRUNTIME_LINKED_PRODUCT=ExampleSprites` and
  `APPRUNTIME_LINKED_PACKAGE=Packages/Games`): the same game and checks,
  linked into a host as its sealed macOS slice or its App.wasm through
  wasm2c.
- **The Mesa host** (`Scripts/test-gl-mesa.sh --product ExampleSprites`):
  the game drawn by Mesa's software renderer, from its Linux slice, its
  App.wasm as a Linux slice and its App.wasm compiled in through wasm2c,
  which must draw the same pixels. `gl-mesa-host.c` reads the bundle's
  files for it and has no fonts, so the label isn't drawn. The ship, the
  map's stars and the rocks must be there, the first rock gone after it
  hits, and everything drawn again in a new context; the frame two
  seconds in must match `Scripts/hosts/ExampleSprites-frame2.png`.

## Changed while building

On 2026-12-06:

1. **Sprites are loaded before the game uses them.** A guest reads
   bundle files only asynchronously, so `SpriteAssets.load()` (or
   `SpriteAssets.shared.load { result in }`) reads `resources/Sprites`
   once, and then `Texture.named(_:)`, `TextureAtlas.named(_:)` and
   `SpriteAssets.shared.tileMap(named:)` are lookups. PNGs are decoded in
   the guest with swift-png, its `SystemZlib` trait off.
2. **No frame rate to ask for.** `Surface` has no setting for one, so
   `SpriteView(scene:isPaused:input:)` draws every frame the host gives,
   and has no `preferredFramesPerSecond`. Nor `debugOptions` yet.
3. **Input is `SpriteInput`,** not `SpriteEvents`: an object the app
   makes and hands to the view and to its scene, which keeps what's held
   down (`isPressed(_:)`, `pointers`, as `ScenePointer`s in scene space)
   and calls `onPointer` and `onKey`. `.onScenePointer` and
   `.onSceneKey` set them.
4. **Sound is `Audio`'s `AudioEngine`,** not a player per node: each
   file is loaded once, and each start of a node is a voice, with pan.
5. **The baked formats** are `BakedSprites`' own: `<name>.spriteatlas`
   beside its pages, `<name>.spritemap` beside its sheets, and
   `<name>.spritefont` beside `<name>.font.png`, little endian, with a
   magic and a version, read by a bounds-checked reader.
   swift-binary-parsing's fork doesn't build Embedded yet (`Scenes.md`).
   `guest.py bundle` runs `sprite-bake` on a `Sprites` folder. BMFont
   files are read with swift-sprite's `SpriteFormats` as they're baked;
   fonts packed in colour channels aren't read. A `.sks` is baked into
   swift-sprite's own form, `SpriteScene`'s, which a guest reads
   without Foundation: `<name>.spritescene`, `<name>.spritetileset` or
   `<name>.spriteactions`, beside `<name>.image0.png`… for images it
   held.
6. **The scene is built on the main actor.** Hosted builds keep
   `SpriteGraph`'s nodes on it and an Embedded build has no actors, so
   `onSceneActor { }` makes a scene from a SwiftUI `App`'s `init` in
   both.
7. **swift-sprite's classes are `@export(interface)`** (swift-sprite
   #73). With Embedded Swift 6.4.2 an app that imports a class makes its
   own copy of the class's metadata, so an `as?` in the module's code
   fails for nodes the app made, and methods the app never calls are
   left out of the vtables it emits, which trapped in `draw(in:)` and
   broke `body.node`. A class that's `@export(interface)` has one
   metadata, its module's. swift-sprite's `Scripts/build-embedded.sh`
   now builds and runs an app that makes and subclasses nodes, to keep
   it so.

## Decided in review

Approved on 2026-12-02.

1. **swift-sprite's own API,** not SpriteKit's. Decided 2026-12-02.
2. **The engine runs in the guest,** on `Surface`, rather than the host
   drawing.
3. **`DynamicSprite` re-exports the engine,** so a guest imports one
   module, and the engine's names stay as they are; files that import
   SwiftUI too qualify the few it shares.
4. **Input is the view's,** in scene coordinates, rather than callbacks
   on nodes.
5. **`Label`s use `DynamicFonts`** (`Fonts.md`) through swift-sprite's
   `BitmapFont` and `TextShaper`; sprites have no contract of their own.
6. **Atlases and tile maps are baked at build time,** and so, since,
   are `.sks` files.
7. **`Packages/Games`**, one package for sprites and scenes.
8. **Physics is ported to Swift** (`Physics2D`, a faithful port of
   Box2D v3, checked against the C library), rather than Box2D's C
   compiled into each guest.
9. **The five swift-sprite changes** upstream.
