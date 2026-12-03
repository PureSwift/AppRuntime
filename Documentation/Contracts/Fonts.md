# Fonts

**Status:** built on 2026-12-03: `DynamicFonts` and `RuntimeFonts` here,
Core Text in DarwinAppRuntime's `DarwinFonts`, FreeType, HarfBuzz and
Fontconfig in LinuxAppRuntime's `LinuxFonts`. The Android and browser
hosts are still to come. What was decided is at the end, and what
changed while building after it.

Module `DynamicFonts`: the platform's fonts, for a guest that draws text
itself. A guest opens a font at a size, maps characters to glyphs,
shapes a line, rasterizes glyphs into pixels, and reads a glyph's
outline. The host's font engine does the work; the guest gets glyphs it
can put in an atlas, a mesh or a path.

| Contract | Kind | iOS / macOS | Android | Linux | Browser |
|---|---|---|---|---|---|
| `FontFace` | contract (no capability) | Core Text (`CTFont`, `CTLine`, `CTFontCreatePathForGlyph`) | `Typeface`, `Paint`, `TextShaper` (API 31), `Path` | FreeType, HarfBuzz, Fontconfig | `FontFace`, `OffscreenCanvas` (outlines only from the app's own files) |

Guest-side Swift: `Typeface`, `FontMetrics`, `Glyph`, `ShapedGlyph`,
`GlyphImage`, `GlyphOutline`.

Who uses it:

- **`DynamicSprite`** (`Sprites.md`): a `Label`'s `BitmapFont` and
  `TextShaper`, from glyph images and shaped lines.
- **`DynamicScene`** (`Scenes.md`): 3D text, extruded from outlines,
  later.
- **`DynamicDrawing`** (`Drawing.md`): its `DrawingFont` measures and
  draws whole strings in the host. When Drawing is reviewed again,
  `DrawingFont` can become a `FontFace` with its own `measure`, so a guest
  has one font object. Not part of this design.

## What shapes it

- **Text isn't any one engine's.** Sprites need glyph images, 3D text
  needs outlines, vector drawing needs measuring. One module serves all
  of them, so each engine adapts it to its own types and none of them
  owns fonts.
- **Not `DynamicText`.** That module, and the `org.pureswift.text`
  names, are the text the user edits (`TextEditor.md`). Fonts are another
  thing, and a guest that draws text needn't link an editor.
- **The font engine is the host's.** A guest can't link FreeType,
  HarfBuzz or Core Text (§7.5), and the platform's fonts, fallback and
  scripts are what users expect.
- **Glyphs, not strings, cross back.** A guest drawing text on its own
  GPU needs where each glyph goes and what it looks like, so the host
  answers with glyph indexes, positions, pixels and outlines rather than
  a finished image.
- **One call per line or batch.** Shaping a line is one call; rasterizing
  is one call for any number of glyphs. A guest caches both; a label that
  doesn't change doesn't call.
- **Answers are bytes.** A contract carries scalars, strings, bytes and
  objects, and no arrays of numbers (`Drawing.md`), so each answer is a
  packed little-endian record, which the guest-side Swift reads into
  structs.

## For a guest

```swift
import DynamicFonts

guard let face = Typeface.named("Avenir Next", size: 32, scale: 2)
    ?? Typeface.system(size: 32, weight: .semibold, scale: 2) else { return }

let metrics = face.metrics                         // ascent, descent, lineGap, capHeight, xHeight
let line = face.shape("Score: 120")                // [ShapedGlyph], visual order
let images = face.rasterize(line.map { $0.glyph })     // [GlyphImage], coverage bytes
let outline = face.outline(line[0].glyph)          // moves, lines, quads, cubics
```

- **Sizes are points, with a scale.** `size` is in points and `scale` is
  pixels per point: what a `Surface`'s frame reports. Metrics, advances
  and outlines are in points; glyph images are in pixels, at `size ×
  scale`.
- **`shape(_:features:)`** returns each glyph with its advance and
  offset, kerning, ligatures, marks and right-to-left runs applied, as
  the platform's shaper does. Missing characters come from fallback
  fonts: a `ShapedGlyph` says which face it's from, and the guest
  rasterizes it from that face.
- **`glyphs(for:)`** maps characters to glyphs without shaping, for an
  atlas made ahead of time (printable ASCII and Latin-1, say).
- **`rasterize(_:)`** returns, for each glyph, its size in pixels, its
  bearing, and one byte of coverage per pixel, unhinted, as Core Text
  draws. Color glyphs (emoji) come back as premultiplied RGBA with a flag.
- **`outline(_:)`** returns the glyph's path in points, y up: the same
  shape a vector renderer or a mesh extruder wants. `nil` for a bitmap
  glyph.

### Fonts in the bundle

Font files in the bundle's `Fonts` folder are registered by the host
before `rt_main`, as `UIAppFonts` does on iOS, and are found by their
PostScript or family names. `Typeface.registeredNames` lists them. There
is no call to register a file at run time.

## The contract

```swift
/// A font at a size, its glyphs, and their shapes.
@DynamicRuntime("org.pureswift.fonts.Face")
public protocol FontFace: AnyObject {

    /// `name` is a PostScript or family name, or nil for the system's
    /// font with `weight` (100 to 900, `Typeface.Weight`) and `design`
    /// (0 default, 1 serif, 2 rounded, 3 monospaced, `Typeface.Design`).
    /// `size` in points, `scale` in pixels per point. Nil if there's no
    /// such font: a name the host doesn't have isn't swapped for another.
    static func make(name: String?, size: Float, scale: Float, weight: Int32, design: Int32) -> Self?

    /// The names of the fonts in the app's bundle, one per line.
    static func registeredNames() -> String

    func identifier() -> Int32

    /// Ascent, descent, line gap, cap height, x height, units per em:
    /// six f32s, in points.
    func metrics() -> [UInt8]

    /// Each character's glyph in this face, a u32 each, 0 for none.
    func glyphs(_ characters: String) -> [UInt8]

    /// Shapes one line. `features` is OpenType features as HarfBuzz
    /// writes them ("-liga,+ss01"), or empty. For each glyph, in visual
    /// order: its glyph (u32), the face it's from (i32: this one's
    /// identifier, or a fallback's), advance, x offset, y offset (f32s,
    /// points), and the UTF-8 offset of its cluster (u32).
    func shape(_ line: String, features: String) -> [UInt8]

    /// A fallback face this face's `shape` used, by its identifier, so
    /// the guest can rasterize from it. Nil once it's gone.
    func fallback(_ identifier: Int32) -> FontFace?

    /// For each glyph given (u32s): width, height (u16s, pixels),
    /// bearing x, bearing y (i16s, pixels), flags (u8: 1 color), then its
    /// pixels: coverage, or RGBA if color.
    func rasterize(_ glyphs: [UInt8]) -> [UInt8]

    /// The glyph's outline in points, y up: a verb (u8: 0 move, 1 line,
    /// 2 quad, 3 cubic, 4 close) and its points (f32 pairs). Empty for a
    /// glyph without one.
    func outline(_ glyph: Int32) -> [UInt8]
}
```

A face is a host object: let it go and the host closes it. Fallback faces
belong to the face that found them.

## The shared host

`RuntimeFonts`: `HostFontFace`, which answers the contract over a
`FontEngine` the host sets, and `HostFontsModule`, which registers the
bundle's `Fonts` folder at launch. `HostFontFace` checks what the guest
sends (sizes, weights rounded to a hundred, at most 4096 glyphs to a
call), numbers the fallback faces shaping used, and packs the records.
The engines are the hosts':

- **DarwinAppRuntime's `DarwinFonts`:** `CoreTextFontEngine`.
- **LinuxAppRuntime's `LinuxFonts`:** `FreeTypeFontEngine`, which follows
  swift-sprite's `SpriteText` (FreeType rasterizing, HarfBuzz shaping)
  and finds fonts and fallbacks with Fontconfig.
- **Android** calls the framework's Java API through swift-java, as
  Silica's `SilicaAndroid` does, so faces, shaping and fallback are the
  system's own (Minikin, over HarfBuzz and FreeType).

| | Rasterize | Shape | Outline | Fallback |
|---|---|---|---|---|
| Core Text | `CTFontDrawGlyphs` into an 8-bit gray context | `CTLine` runs | `CTFontCreatePathForGlyph` | Core Text's cascade list |
| FreeType + HarfBuzz | `FT_Render_Glyph`, no hinting | `hb_shape`, one run per face | `FT_Outline_Decompose` | Fontconfig's match for the missing character |
| Android | `Canvas.drawGlyphs` into an `ALPHA_8` bitmap | `TextShaper` (API 31), else `Paint.getTextRunAdvances` per character | `Paint.getTextPath` | the system's font fallback |
| Browser | `OffscreenCanvas.fillText` per glyph's character | the canvas's own, per run; no glyph indexes, so shaped runs come back as characters | none for system fonts; the app's own fonts parsed in the host | the browser's |

The browser can't name glyphs of system fonts, so there a `Glyph` is a
character and outlines exist only for the app's own fonts. That's the
limit a browser host lives with.

## Capability and the manifest

No capability: fonts are the system's, and reading them reveals nothing
of the user's. The manifest gains nothing; the `Fonts` folder is found by
its name.

## Not in this design

- **Line breaking and paragraphs.** `shape` is one line. Breaking lines
  is the guest's, from advances and clusters, as `SpriteGraph`'s `Label`
  does now. A paragraph call can come later.
- **Variable font axes, and color fonts beyond bitmap emoji** (COLR
  layers, SVG glyphs).
- **Hinting.** Glyphs are unhinted, as Core Text draws them, so they
  match on every host.
- **Downloading fonts.**

## Alternatives weighed

- **A contract in each engine** (`org.pureswift.sprite.Fonts`): what this
  design started with. Turned down in review on 2026-12-02: sprites,
  scenes and drawing would each ask the host for the same thing.
- **In `DynamicText`:** that module is the text the user edits.
- **The host rasterizes whole strings:** simple, but every change of text
  crosses as an image, and no glyph atlas, outline or shaping a guest can
  reuse.
- **FreeType and HarfBuzz compiled into the guest:** the same glyphs on
  every host, but each app ships about 2 MB of font engine and its own
  fonts, and no system fonts, fallback or emoji.

## Example and tests

No example of its own: `ExampleSprites` draws its score with it.

- **`DynamicFonts`:** records read back from bytes, and refused when
  short or too large; the contract's descriptor; `Typeface` through the
  runtime over a stand-in host.
- **`RuntimeFonts`:** `HostFontFace` over a stand-in engine: what it
  refuses without asking the engine, fallback numbers, the rasterize
  limit, the bundle's fonts registered once, and `Typeface` through the
  runtime.
- **`DarwinFonts` and `LinuxFonts`:** metrics, glyphs, shaped lines
  (kerning, Inter's `->` arrow through `calt`, both turned off by
  feature), rasterized glyphs at two scales and outlines, from Inter in
  their fixtures; the system font in each design; a fallback for a
  missing character. Core Text also shapes Hebrew in visual order and
  draws a colour emoji.

## Decided in review

Approved on 2026-12-02.

1. **Fonts are their own module,** `DynamicFonts`, with contracts named
   `org.pureswift.fonts.*`, not in an engine and not in `DynamicText`.
2. **The host answers with glyphs** (indexes, positions, pixels,
   outlines), not finished text images.
3. **Bundle fonts are registered by the host** from a `Fonts` folder at
   launch.
4. **`DrawingFont` can fold into `FontFace`** at Drawing's next review.

## Changed while building

On 2026-12-03:

1. **The engines are the hosts' packages',** not `RuntimeFonts`'s: Core
   Text in DarwinAppRuntime's `DarwinFonts`, and FreeType, HarfBuzz and
   Fontconfig in LinuxAppRuntime's `LinuxFonts`, as each host's other
   platform modules are. AppRuntime fetches none of them, and
   `HostFontFace.engine` is nil until a host sets it.
2. **`fallback(_:)` answers `FontFace?`,** since a contract's instance
   method can't return `Self`; `outline(_:)` takes an `Int32`, since a
   contract carries no `UInt32`, the glyph's bits as they are; and
   `glyphs(_:)` has no argument label, as the other contracts' methods.
3. **Core Text turns kerning off with a kern of 0,** since it doesn't read
   `kern` as a feature setting: `-kern` sets `kCTKernAttributeName`.
4. **FreeType's shaping isn't a bidi algorithm.** A line whose first run
   is right to left is laid out run by run from the right; a line that
   mixes directions keeps its runs in logical order. Core Text's lines are
   ordered as Core Text orders them.
5. **Built for Embedded unchanged.** `guest.py` compiles `DynamicFonts`
   and its dependencies as Embedded Swift for `linux-arm64` with Swift
   6.4.2, in the `swift:6.4` image, and needed no changes.
