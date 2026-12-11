# Scenes

**Status:** a design, approved on 2026-12-02. `DynamicScene` is
implemented (#60) as below, and baking a bundle's scenes and the example
(#61), then physics over `Physics3D` (#62). What was decided is at the
end.

Module `DynamicScene`: 3D scenes in Embedded Swift, with
[swift-scene](https://github.com/PureSwift/swift-scene)'s own API:
`SceneGraph`'s `Scene`, `Node`, `Geometry`, `Material`, `Light`, `Camera`,
`Action`, `Transaction` and `@NodeBuilder`, and `ScenePhysics`,
as swift-scene has designed them. It is the 3D twin of `Sprites.md` and
follows its rules: the engine runs in the guest, draws with OpenGL ES 2.0
on a `Surface`, and a SwiftUI `SceneView` shows it. This page says only
what differs.

It isn't SceneKit's API. swift-scene's `SceneGraph` is SceneKit's model,
Swift-first (`SIMD3<Float>`, `Duration`, a result builder, an
`EntityStore` underneath), and an app written for it runs the same in a
guest, in an SDL app and in swift-scene's tests. swift-scene's own
SceneKit layer, `SceneSCN`, isn't used here.

| Piece | Where it runs |
|---|---|
| Scene graph, actions, transactions, constraints, skinning, hit tests, physics | guest |
| Drawing | guest, GL calls on `Surface` |
| Sound | host, through `Audio` |

`DynamicScene` adds to swift-scene only what joins it to AppRuntime:
`SceneView`, `SceneEvents` (input, with rays into the scene), the GLES 2
`RenderBackend`, an orbit camera, and scenes and textures from the
bundle.

## What shapes it

Everything in `Sprites.md`'s [What shapes it](Sprites.md#what-shapes-it),
and:

- **swift-scene's extension points are where AppRuntime plugs in:**
  `RenderBackend` and `FrameCommandBuffer` for drawing, `SceneSystem` for
  the app's per-frame work, and `Scene.update(by:)` and
  `SceneRenderer.render(target:)` for the frame. Nothing is wrapped.
- **`SceneCore` and `SceneGraph` are close to Embedded:** no Foundation,
  one existential (`any SceneSystem`, class-bound), and `Duration`.
- **swift-scene's renderer is GL 3.3 / ES 3.0, and small** (about 1,100
  lines in `SceneSDL/OpenGL`). Its shaders move to GLSL ES 1.00, and it
  leaves `SceneSDL` for a module that needs no SDL.
- **Models are baked at build time.** swift-scene reads `.dae`, glTF,
  OBJ, 3DMF, `.scn` and USD, with Foundation for most of them. The guest
  reads one baked form, written when the bundle is built with
  swift-scene's decoders ([The baked form](#the-baked-form)).

## For a guest

```swift
// Game.swift: doesn't import SwiftUI.
import DynamicScene

final class Spin: SceneSystem {

    let ship: Node

    init(ship: Node) { self.ship = ship }

    func update(_ scene: Scene, by delta: Duration) {
        ship.eulerAngles.y += Float(delta.components.attoseconds) * 1e-18
    }
}

// After `try await SceneAssets.load()`, which reads the bundle's Scenes folder.
func makeScene() throws(SceneLoadError) -> Scene {
    let scene = try Scene.named("ship")              // ship.scene, baked from ship.glb
    let ship = scene.rootNode.childNode(named: "ship")!
    scene.rootNode.addChildren {
        Node(name: "camera").camera(Camera()).positioned(at: [0, 1.5, 4]).looking(at: .zero)
        Node(name: "floor", geometry: .floor())
    }
    scene.systems.append(Spin(ship: ship))
    return scene
}
```

```swift
// ContentView.swift
import SwiftUI
import DynamicScene

struct ContentView: View {

    @State var scene = try! makeScene()

    var body: some View {
        SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            .onScenePointer { event in
                guard event.phase == .up, let hit = event.hits.first else { return }
                hit.node.runAction(.scale(by: 1.2, duration: .milliseconds(200)))
            }
    }
}
```

Method names follow swift-scene where it has them (`positioned(at:)`,
`looking(at:)`, `camera(_:)`, `childNode(named:)`, `runAction`,
`systems`). `Scene.named(_:)` is `DynamicScene`'s, and `addChildren`
with the builder on an existing node is added to swift-scene ([What
swift-scene needs](#what-swift-scene-needs)).

`Scene` and `Material` are names SwiftUI or the frontend may share; the
rule is `Sprites.md`'s ([Names that SwiftUI also
has](Sprites.md#names-that-swiftui-also-has)): keep the scene in files that
don't import SwiftUI, or write `SceneGraph.Scene`.

### Input

`SceneView`'s pointers and keys come from its `Surface`. A pointer event
carries its point in the view, the `Ray` from the point of view through
it, and `hits`: `scene.hitTest(ray)`, nearest first, worked out only when
the handler reads it. Keys are `DynamicGraphics`' `KeyEvent`s.
`SceneEvents` also keeps what's held down, for a game that reads input in
a `SceneSystem`.

With `.allowsCameraControl`, the view moves its own camera first: one
pointer or the mouse orbits, two pinch, a scroll zooms, as swift-scene's
`scene-viewer` orbits. The camera is the view's, not a node of the app's,
until the app sets `pointOfView`.

### Sound

`DynamicScene` has no audio nodes, because swift-scene has none. An app
plays sounds with `Audio` (`Audio.md`) or `DynamicMedia`, from a
`SceneSystem` or a physics contact.

## How it runs

As `Sprites.md`'s ([How it runs](Sprites.md#how-it-runs)), with:

- **`SceneView(scene:pointOfView:options:events:)`** makes its
  `Surface` the first time it's shown, and puts its `GLSurface` in the IR.
  The surface sets the pace, as `SpriteView`'s does: there's no frame
  rate to choose. Pointer phases are `DynamicGraphics`' (`.down`, `.move`,
  `.up`, `.cancel`).
- **A frame:** input to the handlers and the orbit camera;
  `scene.update(by:)` (actions, constraints, the app's systems and the
  physics world, transactions' completions); then
  `SceneRenderer.render(target:)` with the GLES 2 backend. `isPaused`
  stops the scene moving; the view still draws when the camera moves.

### The GLES 2 backend

`GLES2SceneBackend`, a `RenderBackend` that is swift-scene's own
`OpenGLRenderer` in its ES 2.0 dialect (`SceneGL`'s `GLDialect`), loading
the guest's `CGLES2` imports by name through `rt_gles2_function`. There
is no second renderer to keep in step: swift-scene checks its ES 2.0
frames against OpenGL 3.3's under Mesa.

- Shaders in GLSL ES 1.00 for every `LightingModel` (`physicallyBased`,
  `blinn`, `phong`, `lambert`, `unlit`), up to eight lights a draw,
  textures for every material property.
- **Vertex arrays:** none; attributes are set at each draw.
- **32-bit indices** need `OES_element_index_uint`. Without it they're
  made 16-bit where they fit, or the mesh is drawn without indices.
- **Left out on ES 2.0:** post-processing, environment reflections and
  backgrounds, shader modifiers and multisampling.
- **Shadows** need depth textures (`WEBGL_depth_texture`). The first
  version draws none; they come second, on hosts that have them.
- Transparent geometry is sorted back to front.
- After `contextLost`, buffers and textures are made again from the
  `MeshBuffer`s and images the scene keeps.

### The baked form

**What it is.** A model file the app ships (`ship.glb`, `ship.dae`,
`ship.usdz`) is turned, when the bundle is built, into `ship.scene`: a
binary file holding exactly what swift-scene's `Scene` holds after
decoding the model, in the layout swift-scene keeps it in memory. The
guest reads that file, not the model. It is to a model what a compiled
`.scnassets` is to Xcode: the work of reading a format is done once, on
the build machine.

**Why.** The decoders can't run in a guest:

- Most of `SceneFormats` and `SceneUSD` import Foundation (XML for
  Collada, JSON for glTF, property lists for `.scn`), which a guest
  doesn't have.
- They are large: every format's parser, its quirks and conversions
  (up axes, units, triangulating polygons, splitting vertices by normal
  and UV), about 15,000 lines across the two modules. Each app would
  carry all of it to read the one or two formats it uses.
- They are slow to run where it matters least: on the user's device, at
  every launch, for the same file.

On the build machine, the full decoders run with Foundation, once.

**How it's made.** `Scripts/build-bundle.sh` (`guest.py bundle`) finds
the model files at the top of the app's `resources/Scenes` folder
(`.obj`, `.gltf`, `.glb`, `.dae`, `.usd*`, `.ply`, `.stl`, `.3dm`,
`.3dmf`, `.scn`) and runs `scene-convert --baked --strict` on each, so a
model that doesn't convert fails the bundle: decode with swift-scene's readers, as
`scene-viewer` does, then write the `Scene` out. The `.scene` file goes
in the bundle in place of the model; the model doesn't ship. Textures
are written beside it in `<name>_textures/`: PNG and JPEG files as they
are, embedded images and other formats (HDR, EXR) as PNG. Materials name
them by their path relative to the `.scene` file.

**What's in it.**

| Section | Holds |
|---|---|
| header | the magic `SCNA` and the format version |
| strings | every name and string (nodes, materials, texture paths, shader modifiers), once each |
| materials | each `MaterialDescriptor`: lighting model, alpha mode, each property's color, scalar or texture, its sampler and transform, the factors, blend and cull modes |
| geometries | each geometry's name, its primitive or `MeshBuffer` (each vertex stream's floats, then 16- or 32-bit indices as decoded, submeshes and bounds), and its materials by index |
| nodes | the tree in depth-first order: parent index, name, transform and pivot, visibility, which geometry, its camera and its light |
| constraints | look-at, distance, billboard and acceleration, targets by node index |
| scene | the background, and whether it's paused |

Every field is a fixed width and every list has its count first.
Geometries and materials are kept once and referred to by index, so
nodes that share them still do. The sections follow one another; there
are no offsets.

Skins and keyframe animations aren't in it: `SceneGraph` has no types
for them yet, so a decoded scene holds neither. They join the format
when it does, with a new format version. A scene's systems, running
actions and clock aren't kept, being what it runs rather than what it
holds; constraints made by closures and particle systems are refused
when baking, not dropped.
Reading is done with [swift-binary-parsing](https://github.com/PureSwift/swift-binary-parsing),
PureSwift's fork, which swift-scene already uses for 3DMF and USDC
files: bounds-checked, with typed errors, and no Foundation. A truncated
or damaged file is an error, never a crash: every count is checked
against the bytes left before anything that size is made, and every
index, range and image size against what it refers to. Meshes are kept
as `MeshBuffer` holds them, stream by stream, so a scene reads back
exactly as it was decoded; the renderer interleaves them when it
uploads them, as it does for any mesh.

**How it's read.** A guest reads files only asynchronously, so
`SceneAssets.load()` reads the bundle's `Scenes` folder, its
`<name>_textures` folders included, once. Then `Scene.named("ship")`
gives `ship.scene`'s bytes to `Scene(archive:)`, making a new scene each
time. Textures load by their paths, relative to the `.scene` file, the
first time they're drawn, and are kept: decoded in the guest by swift-png
(without the system's zlib), through `GamePNG`. JPEG textures don't
decode in the guest yet, and draw untextured.

**Whose format it is.** swift-scene's, in a new module `SceneArchive`
(reading and writing, over `SceneGraph` and `BinaryParsing`), so
`SceneGraph` itself gains no dependency. It needs no Foundation, so an
SDL app or a tool can load it too, and swift-scene's
tests can check that a scene read back equals the one decoded from the
source. A file of another format version is refused
(`SceneArchiveError.version`, which `Scene.named` reports as
`SceneLoadError.version`). The bundle is rebuilt with the app, so the
two always match.

**What it isn't.** Not a format for exchange: nothing but swift-scene
reads it, and it is never edited. Not for files that arrive at run time
(a downloaded `.usdz`): those still need a decoder in the guest
([Not in this design](#not-in-this-design)).

**The alternative: ship GLB.** glTF's binary form is nearly a baked
format already: one JSON header and a binary buffer of vertex data. A
guest could read it with a small JSON parser of its own, without
Foundation. It would be a standard the app's artists can open, rather
than a format of swift-scene's. But every other format would still be
converted to it at build time, the JSON header still has to be parsed,
and swift-scene's own descriptors (its materials, constraints and
QuickDraw 3D shapes) don't all have glTF forms. The design picks the
baked form; GLB is the fallback if a format of swift-scene's own isn't
wanted.

## Packages

| Module | Package | Embedded | What |
|---|---|---|---|
| `DynamicScene` | `Packages/Games` | yes | re-exports `SceneCore`, `SceneGraph`, `SceneArchive` and `ScenePhysics`; `SceneView`, `SceneEvents`, `GLES2SceneBackend`, the orbit camera, `SceneAssets` and `Scene.named` |
| `SceneCore`, `SceneGraph`, `ScenePhysics` | swift-scene | yes, after the changes below | the engine |
| `SceneGL` | swift-scene, new | yes | the GL renderer, out of `SceneSDL`, with a GLSL ES 1.00 path |
| `SceneArchive` | swift-scene, new | yes | the baked form, read and written with `BinaryParsing` |
| `BinaryParsing` | PureSwift/swift-binary-parsing (fork) | yes, after the change below | the parser the baked form is read with |
| `Physics3D` | swift-scene, new | yes | Box3D ported to Swift, under `ScenePhysics` (swift-scene #94 to #103) |

No new contract and no host module: everything the host does here,
`Surface` and `Audio` already do.

### What swift-scene needs

1. **`SceneCore`, `SceneGraph` and `ScenePhysics` build Embedded.** No
   `simd` import on Apple platforms in a guest, no `Synchronization` in
   `ScenePhysics`, typed throws, and `Duration` only where Embedded has
   it. A CI job builds them with the wasm Embedded SDK.
2. **Physics in Swift.** `ScenePhysics` moves from the C Box3D to
   `Physics3D`, a port of it, for the reasons and in the way
   `Sprites.md` ports Box2D ([Physics in Swift](Sprites.md#physics-in-swift)).
   Box3D is younger than Box2D and still changing, so it's ported second,
   from a pinned revision, sharing what it can with `Physics2D` (the
   dynamic tree, graph coloring, the solver's shape). Until then a
   guest's scenes have no physics world.
3. **The renderer leaves `SceneSDL`** as `SceneGL`, which takes a GL
   loader rather than SDL, and gains GLSL ES 1.00 shaders beside its
   3.30 and 3.00 ES ones.
4. **A baked scene format,** in `SceneArchive`, that `scene-convert
   --baked` writes and a guest reads without Foundation.
5. **Two conveniences:** `addChildren` with the builder on an existing
   node, and `scene-viewer`'s orbit camera made public in `SceneGraph`.
6. **swift-binary-parsing from PureSwift's fork.** swift-scene depends on
   `apple/swift-binary-parsing`, pinned to 0.0.4; it moves to
   `PureSwift/swift-binary-parsing`. The fork builds Embedded only as a
   separate target, `BinaryParsingEmbedded`, when `ENABLE_EMBEDDED` is
   set. AppRuntime's guests are made Embedded by the Swift SDK, with the
   same targets (`Package.swift`), so the fork changes to let
   `BinaryParsing` itself build under the wasm Embedded SDK, with a CI
   job that does. Its macros run on the build machine, as
   `DynamicRuntimeMacros` do.

## Not in this design

- **Text and shapes from paths** in 3D: extruded meshes from
  `DynamicFonts`' glyph outlines (`Fonts.md`), next.
- **`SceneReality`,** swift-scene's ECS surface, which is planned there.
- **Shader modifiers, post-processing techniques and Metal.**
- **Loading arbitrary model files at run time** (a downloaded `.usdz`): an
  app that needs it bakes on its server, or waits for decoders without
  Foundation.
- **Sprites over a 3D scene.** Both draw on GL ES 2, so the sprite backend
  could draw into the same frame after the scene; once both exist.
- **SceneKit's API** and `SceneSCN`.

## Alternatives weighed

- **SceneKit's API, through `SceneSCN`** made Embedded: turned down in
  review on 2026-12-02. It wraps `SceneGraph` in `NSObject`s and `Any`,
  which a guest has neither of, for an API the Swift-first one covers.
- **The host draws with SceneKit on Apple platforms,** and swift-scene
  elsewhere: turned down for `Sprites.md`'s reasons.
- **Decoding models in the guest:** every format's decoder in every app,
  most needing Foundation. Baking is what Xcode does with `.scnassets`.
- **GL ES 3 / WebGL 2 first:** 3D gains more from it than sprites do
  (instancing, 32-bit indices, depth textures). Still later, since every
  host's `Surface` changes first. The renderer's ES 3.0 shaders exist for
  when it does.

## Example and tests

`examples/ExampleScene`: a baked model turned by a system; a floor, a
light, and physics boxes that fall on it; tap a box to push it; the
camera orbits. It runs under WasmKit, as a sealed slice and through
wasm2c.

**As built** (#61, with physics from #62): `Packages/Games/Examples/ExampleScene`
bakes a textured ship (`ship.obj`, its `.mtl` and a PNG) that a system
turns over a floor ringed by six crates. The crates are bodies on the
floor's in the scene's physics world: a tap on one throws it up, turning,
and it lands where it was. A tap on the ship pulses it, and the count
shows under the view. The crates start on the floor rather than falling
onto it. `ExampleSceneTests` runs
it on the host, `ExampleSceneWasmTests` under WasmKit, `LinkedSlice` as
the sealed macOS slice and through wasm2c, and
`Scripts/test-gl-mesa.sh --product ExampleScene` as the Linux slice,
the wasm2c slice and wasm2c compiled in on Mesa, which draw the same
pixels and match `Scripts/hosts/ExampleScene-frame2.png`. The WasmKit
and LinkedSlice tests tap a crate, miss it while it's in the air, and hit
it again once it lands.

- **Frontend:** `SceneView` makes one `GLSurface` node and keeps it.
- **`DynamicScene`:** rays through the view's points for perspective and
  orthographic cameras; hits nearest first; the orbit camera.
- **swift-scene, Embedded:** `SceneGraphTests` and `ScenePhysicsTests`
  built for the wasm Embedded SDK and run under WasmKit.
- **The GLES 2 backend,** under the Mesa test host: the frames
  swift-scene's GL tests draw, drawn through `CGLES2` and compared.
- **The baked form:** a scene read back from it equals the one decoded
  from the source file.

## Decided in review

Approved on 2026-12-02.

1. **swift-scene's own `SceneGraph` API,** not SceneKit's. Decided
   2026-12-02.
2. **The engine runs in the guest,** as for sprites.
3. **`DynamicScene` re-exports the engine;** the app's per-frame work is
   a `SceneSystem`.
4. **Input carries rays and hits,** and the view has its own orbit
   camera.
5. **Models are baked** to swift-scene's own `.scene` form at build time.
6. **The renderer moves to a `SceneGL` module** with a GLSL ES 1.00 path;
   no shadows in the first version.
7. **Physics is ported to Swift** (`Physics3D`, from Box3D), after
   `Physics2D`; scenes in a guest have no physics until then.
8. **The baked form is read with PureSwift's swift-binary-parsing,**
   which swift-scene moves to from Apple's.
9. **The six swift-scene changes** upstream.
