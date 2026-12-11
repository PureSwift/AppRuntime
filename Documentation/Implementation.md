# DynamicRuntime — Phase One Implementation

Status of the shared code against [the design](DynamicRuntime.md): what
exists, how it fits together, where it departs from the design, and what the
toolchain allows today.

Toolchain: Swift 6.4.2 (`.swift-version`) with the matching Embedded wasm
Swift SDK.

## 1. Scope

Phase one covers roadmap items 1 and 2 (§16) for the shared code, plus guest
builds and the first provider contracts:

| Roadmap item | Status |
|---|---|
| `rt.h` runtime core with the Swift-registry backend, linked natively and behind a WasmKit import shim; same test app in both modes | done: `RuntimeCore`, `RuntimeNative`, `RuntimeWasm` (`Packages/RuntimeWasm`); the example app passes in both modes |
| `@DynamicRuntime` / `@DynamicCallback` macros and guest proxy generation | done: `DynamicRuntimeMacros`, `DynamicRuntime` |
| Guest builds: sealed native slices, `App.wasm` reactor, universal bundle (§7.5) | done: `Scripts/guest.py` and wrappers. A Linux slice is `libapp.so`, which a runner loads as it is (§7.6) |
| Provider contracts: Bluetooth, Location | declared: `DynamicBluetooth`, `DynamicLocation`; the platform hosts implement them |
| URL and HTTP | declared: `DynamicNetworking`; `RuntimeNetworking` implements it over Swift Foundation's `URLSession` for any host written in Swift, on Apple platforms and on Linux, where `URLSession` is `FoundationNetworking` over libcurl. The Darwin host has its own `DarwinNetworking`, which it's a port of; the Linux host registers it, with `deliver` on its main loop. Callbacks arrive on a queue of each session's own and reach the guest on the main thread through `HostNetworkingModule.deliver`, which a host with a loop of its own points at that loop; what the contracts couldn't do as asked goes to `HostNetworkingModule.log` |
| Number and date formatting, dates and sorting | declared: `DynamicFormatting`; `RuntimeFormatting` implements `LocaleInfo`, `NumberFormat`, `DateFormat`, `SystemClockInfo`, `TimeZoneInfo`, `CalendarInfo` and `Collator` over Swift Foundation for any host written in Swift, on Apple platforms and Linux (`Documentation/Contracts/Formatting.md`). The guest has `SystemClock`; Foundation's `Calendar`, `TimeZone` and `Locale` for a guest wait for swift-embedded-foundation's platform hooks. The Linux and Darwin hosts register it. What a guest asks for that the contracts don't know, such as an unknown style or time zone, is replaced and told to `HostFormattingModule.log`, which the host points at its logger |
| Guest executor and `Clock` contract (§5.4, §7.4) | done: `GuestExecutor`, `RuntimeClock`, `HostClock`; runs in `App.wasm` and every native slice (arm64 ELF needs `Scripts/fetch-embedded-linux.sh`) |
| `Permissions`, `Bundle` and `Application` built-ins (§7.4) | declared: `Permissions`, `AppBundle`, `Application` in `DynamicRuntime`; tested against fake hosts. `Application` opens URLs and keeps the screen awake (`Contracts/Application.md`), with `HostApplication`'s hooks for a platform host, and the frontend makes one of its own for `openURL`, `OpenURLAction`, `onOpenURL`, `scenePhase` and `idleTimerDisabled`; `examples/ExampleUI`'s System tab. No platform host opens a URL or keeps the screen awake yet |
| Async wrappers over the provider contracts (§6.2.1) | done: `EventStream`, `withCallback`, and an `Async…` wrapper per contract; tested against fake hosts |
| Observation stopgap (§5.3) | done: `DynamicObservation`, `ObservationMacros` (`Observation` in guest builds) |
| SwiftUI frontend, render IR and renderer contract (§9) | done: `DynamicSwiftUI` (`SwiftUI` in guest builds), `DynamicUI`, `Documentation/RenderIR.md`; no players |
| wasm2c import shim (§11) | done: `Scripts/wasm2c-shim.py` (WABT's wasm2c); `ExampleApp` and `ExampleUI` pass through it |
| Files (§7.9) | done: `DynamicFiles` (the `Files` contract and the guest's `FileManager`), and `HostFiles` in `RuntimeHost`, the contract over POSIX calls for the Darwin and Linux hosts; `examples/ExampleFiles`. The Darwin host registers it on iOS and macOS (DarwinAppRuntime's `DarwinFiles`). Android and the browser need their own host side |
| Documents (`Contracts/Documents.md`) | done on the guest side, with the shared host side: `DynamicDocuments` (the `Documents` and `DocumentGrant` contracts, the guest's `DocumentPicker`, `Document` and `ContentType`, and the `fileImporter` and `fileExporter` modifiers), grant directories in `HostFiles`, and `RuntimeDocuments` (`HostDocuments`, the contracts over a host's `DocumentPresenter`); the `.userFiles` capability and `documentTypes` in the manifest; `examples/ExampleDocuments`. `Documents` has the system's photo picker too, `open(from: .photoLibrary)` (`Contracts/Photos.md`), which falls back to the file picker for images and videos on a host without one. The Darwin host shows the pickers on iOS and macOS (DarwinAppRuntime's `DarwinDocuments`), and has no photo picker yet; no other host does yet |
| Media players (`Contracts/MediaPlayer.md`, `Contracts/NowPlaying.md`) | done on the guest side, with the shared host side: `DynamicMedia` (the `MediaPlayback` contract, the guest's observable `MediaPlayer`, the `VideoPlayer` view and node, `AudioPlayer`, and what's playing, its buttons and background playback), and `RuntimeMedia` (`HostMediaPlayback`, the contract over a host's `MediaPlatform` and `MediaEngine`); the `.audio` capability, with `background`; `examples/ExampleMedia`. A file's tags and artwork, read without playing it, and choosing a video's subtitle and audio tracks (`Contracts/MediaFiles.md`): the `MediaMetadata` contract, `MediaTags`, and `HostMediaMetadata` over the platform's `readTags`. The Darwin host plays through `AVPlayer`, shows what's playing and plays on in the background (DarwinAppRuntime's `DarwinMedia`); no other host does yet, and no host reads tags or lists tracks yet |
| Audio (`Contracts/Audio.md`) | done on the guest side, with the shared host side: `DynamicAudio` (the `AudioOutput`, `Sound`, `Voice` and `AudioStream` contracts, the guest's `AudioEngine` and `PCMStream`, and `PCMBuffer`), and `RuntimeAudio` (`HostAudioOutput`, the contract over a host's `AudioPlatform`); the `.audio` capability. No host plays it yet: DarwinAppRuntime's `AVAudioEngine` and LinuxAppRuntime's SDL3 come next |
| Text editing (`Contracts/TextEditor.md`) | done on the guest side, with the shared host side: `DynamicText` (the `TextStorage` contract, the guest's observable `TextBuffer`, and the `TextEditor` view and node, for a buffer or a `String` binding), `@FocusState`, `focused` and the keyboard's two modifiers in the frontend, with the `focus` event, and `RuntimeText` (`HostTextStorage`, the contract over a host's `TextPlatform` and `TextEngine`, with `TextCoding`, `TextSearch` and `MemoryTextEngine`); `examples/ExampleText`. The Darwin host holds texts in `UITextView` and `NSTextView`, with its own undo history, and shows them in `TextEditor` nodes (DarwinAppRuntime's `DarwinText`); no other host does yet |
| Clipboard (`Contracts/Clipboard.md`) | done on the guest side, with the shared host side: `DynamicClipboard` (the `Clipboard` contract and the guest's `Pasteboard`), `textSelection` in the frontend, and `RuntimeClipboard` (`HostClipboard`, the contract over a host's `ClipboardPlatform`, and `MemoryClipboard`); `examples/ExampleClipboard`. The Darwin host copies and pastes through `UIPasteboard` and `NSPasteboard` (DarwinAppRuntime's `DarwinClipboard`); no other host does yet |
| Secrets and sign-in (`Contracts/Secrets.md`) | done on the guest side, with the shared host side: `DynamicSecrets` (the `Secrets` contract and the guest's `Keychain`) with `RuntimeSecrets` (`HostSecrets`, over a host's `SecretStore`), and `DynamicAuthentication` (the `WebAuthentication` contract and the guest's `WebAuthenticationSession`) with `RuntimeAuthentication` (`HostWebAuthentication`, over a host's `WebAuthenticationPresenter`); the `.secrets` capability and the manifest's `authenticationSchemes`; `examples/ExampleSignIn`. The Darwin host keeps secrets in the Keychain and shows the provider's page with `ASWebAuthenticationSession` (DarwinAppRuntime's `DarwinSecrets` and `DarwinAuthentication`); no other host does yet |
| Calendar events (`Contracts/Calendars.md`) | done on the guest side, with the shared host side: `DynamicCalendar` (the `Calendars` contract with its calendar and event records, and the guest's `EventStore`, `Event`, `EventCalendar`, `RecurrenceRule` and `CivilDate`), and `RuntimeCalendar` (`HostCalendars`, the contract over a host's `CalendarStore`, and `MemoryCalendarStore`); the `.calendars` capability with its two levels; `examples/ExampleCalendar`. No platform host has a calendar store behind it, so no real calendar has been read |
| Contacts (`Contracts/Contacts.md`) | done on the guest side, with the shared host side: `DynamicContacts` (the `Contacts` contract with its record, and the guest's `ContactStore`, `Contact`, `LabeledValue` and `ContactDate`), and `RuntimeContacts` (`HostContacts`, the contract over a host's `ContactDirectory`, and `MemoryContactDirectory`); the `.contacts` capability, which says whether an app writes; `examples/ExampleContacts`. No platform host has an address book behind it, so no real contact has been read |
| Photo library (`Contracts/Photos.md`) | done on the guest side, with the shared host side: `DynamicPhotos` (the `Photos` contract with its fetch results and original files, the guest's `PhotoLibrary`, `PhotoAsset`, `PhotoAlbum`, `PhotoFetchResult` and `PhotoFile`, and the `PhotoView` view and `Photo` node), and `RuntimePhotos` (`HostPhotos`, the contract over a host's `PhotoStore`, with `PhotoFileFormat` and `MemoryPhotoStore`); the `.photoLibrary` capability, which says whether an app browses or only adds; `examples/ExamplePhotos`. No platform host has a library behind it or draws a `Photo` node, so no real photo has been shown |
| Transfers (`Contracts/Transfers.md`) | done on the guest side, with the shared host side: `DynamicTransfers` (the `Transfers` contract, the guest's `TransferManager` and observable `Transfer`), and `RuntimeTransfers` (`HostTransfers`, the contract over a host's `TransferEngine`s, with `URLSessionTransferEngine` for transfers in the host's process and `MemoryTransferEngine`); `examples/ExampleTransfers`. No platform host carries a transfer on after the app closes |
| Environment values and split views (`Environment.md`) | done on the guest side: `Renderer`'s `environment()` and the `environment` event, and `RenderEnvironment` in `DynamicUI`; in the frontend, `@Environment(.colorScheme)` and the window's other values, an app's own `EnvironmentKey`s, `environment(_:_:)`, `dismiss`, `isPresented`, `isEnabled`, `preferredColorScheme(_:)`, `NavigationSplitView` (a stack on an older renderer) and `List(selection:)`; `examples/ExampleNotes`. No platform host reports the values or draws a split view yet |
| Gestures, shortcuts, commands and detents (`Input.md`) | done in the frontend: `DragGesture`, `LongPressGesture`, `TapGesture`, `gesture(_:)`, `onLongPressGesture` and `@GestureState`; `keyboardShortcut` with `KeyEquivalent` and `EventModifiers`; `commands` with `CommandMenu` and `CommandGroup`; `presentationDetents`, `presentationDragIndicator` and `interactiveDismissDisabled`; the render IR's modifiers, the `Commands` nodes and the `drag`, `pressing` and `detent` events; `examples/ExampleUI`'s card, menu, shortcuts and detents. No platform host does any of it yet |
| Linux on 32-bit PowerPC (`PowerPC.md`) | in the build script: the `linux-ppc7400` (G4) and `linux-ppc750` (G3) targets with swift-linux's toolchain, the big-endian format and AltiVec checks, and `Scripts/support/ppc32.c`; the byte-order audit and tests pinning the formats' bytes. No Swift guest's PowerPC slice is built yet: swift-linux's toolchain isn't installed here |
| Maps (`Contracts/Maps.md`) | done on the guest side, with the shared host side: `DynamicMapKit` (`MapKit` in guest builds: the `Maps` contract, `MapProvider`, and SwiftUI's `Map` with `Marker`, `Annotation`, `MapPolyline`, `MapPolygon`, `MapCircle`, `UserAnnotation`, camera positions, styles, controls, `onMapCameraChange`, `onMapTap` and `onMapLongPress`), and `RuntimeMaps` (`HostMaps`, the contract over the service a host is built with); `_RenderContainerView` in the frontend, for a module's node with children and events; `examples/ExampleMaps`. No platform host draws a `Map` node yet |
| Images (`Contracts/Drawing.md`, its image part) | done on the guest side, with the shared host side: `DynamicDrawing` (the `DrawingImage` contract, and `Image(contentsOf:)`, `Image(data:)`, `Image(pixels:width:height:scale:)`, `size` and `decodableTypes` on the frontend's `Image`), and `RuntimeDrawing`'s image half (`HostImages` and `HostImage`, the contract over a host's `ImageDecoder`, with `MemoryImageDecoder`); in the frontend, an `image` prop on the `Image` node, `aspectRatio`, `scaledToFit`, `scaledToFill`, `clipped`, `Size`, and `ScrollView.zoomable`; `examples/ExampleImages`. The canvas, bitmaps and fonts are built too: the frontend's `Point`, `Vector`, `Rect` and `AffineTransform`, `DynamicDrawing`'s `Path`, `GraphicsContext`, `BitmapContext`, the drawing format, `Canvas` and shapes of an app's own, the `DrawingCanvas`, `DrawingBitmap` and `DrawingFont` contracts, and `RuntimeDrawing`'s `DrawingPlayer`, `HostCanvas`, `HostBitmap` and `HostFont` over a host's `DrawingBackend` and `DrawingRenderer`; `examples/ExampleDrawing`. No platform host decodes or draws an image, or draws a canvas, yet |
| Camera (`Contracts/Camera.md`) | done on the guest side, with the shared host side: `DynamicCamera` (the `CameraCapture` contract, the guest's observable `Camera`, and the `CameraPreview` view and node), and `RuntimeCamera` (`HostCameraCapture`, the contract over a host's `CameraPlatform` and its engines); the `.microphone` capability beside `.camera`; `examples/ExampleCamera`, which saves to the photo library. No platform host has a camera behind it or shows a `CameraPreview` node, so no real photo has been taken |
| Background tasks (`Contracts/BackgroundTasks.md`) | done on the guest side, with the shared host side: `DynamicBackgroundTasks` (the `BackgroundTasks` contract, and the guest's `BackgroundTaskScheduler` with its requests, runs and activities), and `RuntimeBackgroundTasks` (`HostBackgroundTasks`, the contract over a host's `BackgroundScheduler`); `backgroundTasks` and its capability in the manifest; a `.background` option for a notification's button, and `wakesApp` for a push; `examples/ExampleBackground`. The Darwin host schedules tasks and holds the app for activities, and starts the guest without a window (DarwinAppRuntime's `DarwinBackgroundTasks`); no other host does yet |
| Notifications (`Contracts/Notifications.md`) | done on the guest side, with the shared host side: `DynamicNotifications` (the `Notifications` and `PushNotifications` contracts, and the guest's `UserNotificationCenter` with its content, triggers, categories, responses and push subscription), and `RuntimeNotifications` (`HostNotifications`, both contracts over a host's `NotificationPresenter`); `remote` and `exactTiming` on the manifest's capability, and Android's `googleServices`; `examples/ExampleNotifications`. The Darwin host shows and schedules them on iOS and macOS, and registers for push (DarwinAppRuntime's `DarwinNotifications`); no other host does yet |
| Defaults (§7.9) | done: `DynamicDefaults` (the `Defaults` contract, the guest's `UserDefaults` and `@AppStorage`), and `HostDefaults` in `RuntimeHost` with a file-backed store; `examples/ExampleDefaults`. The Darwin host keeps the values in a `UserDefaults` suite of the app's own (DarwinAppRuntime's `DarwinDefaults`) |
| Model store (§7.9) | done: `DynamicCoreModel` (the `ModelStore` contracts, and for the guest `RuntimeModelStorage`, `FetchedResults` and `Query` over CoreModel), and `RuntimeCoreModel` (`HostModelStore`, the contracts over any CoreModel backend, with an in-memory provider); `examples/ExampleModel`. The Darwin host keeps stores in Core Data (DarwinAppRuntime's `DarwinModelStore`); the Linux host needs a provider, and Android and the browser a host side of their own |
| Web views (§9.6) | done on the guest side: `DynamicWebKit` (`WebKit` in guest builds) with the `WebContent` contract, `WebPage` and the `WebView` view and node; `examples/ExampleWeb`. `WebContent` (`Contracts/WebKit.md`) also has what a browser and a mail reader need: `WebPage.Configuration` with private data stores and pages without remote content or scripts, new pages, downloads (`WebDownload`), find and the find bar, the security state, permission requests, snapshots, removing data, the user agent, zoom and gestures, each said in `features()`, and what an app talks to its pages with: user scripts, script messages with replies, and URL schemes the app answers. The Darwin host implements the page and its navigation over `WKWebView` on iOS and macOS (DarwinAppRuntime's `DarwinWebKit`), and the Linux host over WPE WebKit (LinuxAppRuntime's `LinuxWebKit`, through PureSwift/WebKit); both implement the scripts and schemes, and no host the browser features yet |
| OpenGL ES 2.0 for guests, the surface and its input (§8.1, §8.2, §8.6) | done on the guest side and for both wasm engines: `CGLES2` (`gles2.h`), `DynamicGraphics` (`Surface`, `SurfaceDelegate`, `SurfaceEvents`), the `GLSurface` view, and the import shim `CRuntimeGL`, generated with the header by `Scripts/gles2.py`; `examples/ExampleGL`, which draws correctly on Mesa under a test host (`Scripts/test-gl-mesa.sh`). The Darwin host makes the GL context and sends input on iOS and macOS (DarwinAppRuntime's `DarwinGraphics`); no other platform host does yet |

Not in phase one: platform hosts and backends (ObjC, JNI), renderers
(players), the platform packagers (the portable manifest → an iOS
`Info.plist` or an `AndroidManifest.xml`), GL contexts and frame loops,
which are each host's. TCP and UDP are not part of the spec.

## 2. Layout

```
            guest (Embedded Swift)                     host
 ┌───────────────────────────────────────┐   ┌──────────────────────────────┐
 │ app            ExampleApp, rt_main     │   │ Swift implementations        │
 │ contracts      Dynamic*, @macros       │   │ (ExampleHost) use the same   │
 │ DynamicRuntime proxies, rt_dispatch    │   │ proxies, via RuntimeNative   │
 │ RuntimeABI     wire model              │   │                              │
 │ CRuntime       rt.h                    │   │ RuntimeWasm   WasmKit shim   │
 └──────────────┬────────────────────────┘   │ RuntimeNative rt_* symbols   │
                │ rt_* (wasm imports or C)    │ RuntimeCore   handle table,  │
                └────────────────────────────▶│               registry       │
                                              └──────────────────────────────┘
```

- `RuntimeCore.HostRuntime` is instance-based. `RuntimeNative` exports the
  `rt_*` C symbols over `NativeRuntime.shared`; `RuntimeWasm`, a package of
  its own (§3), binds a wasm instance's `rt` imports to any `HostRuntime`, normally the same shared one,
  so host objects and wasm objects live in one handle table.
- Each object made by `rt_implement` remembers its `Guest`: the wasm instance
  (`WasmGuest`, called through its exports), native code in the process
  (`NativeGuest`, called through its `rt_dispatch` export), or the host's own
  Swift code once it uses the direct binding (`HostGuest`, §3).
- **Host Swift code is a native guest.** A Swift implementation of a contract
  is registered as a class with a static-method table. Its instances are
  exported with `rt_implement` through the native `rt_*` symbols, and it
  receives object arguments as proxies. The Swift-registry backend is
  therefore the same proxy and dispatch code the guest uses, and a host
  object can be recovered with `NativeRuntime.swiftObject(for:)`.

## 3. Decisions and departures from the design

**Need your review:**

1. **Error messages from guests.** A guest-implemented method that throws
   returns `RT_ERR_THROWN`, but `rt.h` gives a guest no way to pass a
   message. In native mode the message crosses in-process
   (`Exported.takeDispatchErrorMessage()`); from a wasm guest it is lost.
   This belongs with the error-model open question (§15).
2. **`rt_error_message` with `cap == 0`** reports the length without
   clearing the message, so a caller can size its buffer and read it.
   Any read with `cap > 0` clears it.

**Implementation choices:**

- **Host builds of `DynamicRuntime`.** A host links an app's sealed slice
  next to its own Swift code, which uses `DynamicRuntime` for its proxies
  and exports. Both defined `rt_dispatch` and `rt_finalize`, and the host's
  exports went through the C `rt_implement` the slice uses, so the runtime
  took them for the app's. Now:
  - The `GuestExports` package trait (on by default) gates `DynamicRuntime`'s
    `@c(rt_dispatch)` / `@c(rt_finalize)`. Hosts depend on AppRuntime with
    `traits: []`. `guest.py` passes each package's default traits to
    `swiftc`, as SwiftPM does.
  - `Runtime` and `Exported` call through `Runtime.binding`
    (`RuntimeBinding`): the `rt_*` functions (`CRuntimeBinding`) by default,
    or `DirectRuntimeBinding`, which calls a `HostRuntime` as a given guest.
    `NativeRuntime.bindDirectly()` sets it, with `NativeRuntime.host` (a
    `HostGuest`, whose `dispatch` calls `Exported.dispatch`) as the guest.
  - `NativeGuest`, the app, calls the `rt_dispatch` / `rt_finalize` it's
    given: `start(rt_main, dispatch: rt_dispatch, finalize: rt_finalize)`.
    With the trait on they default to `DynamicRuntime`'s, so in-process
    guests (this package's tests) need nothing.
  - `HostRuntime` keys each implementation by its guest, so the app's and
    the host's contexts, both numbered from 1, stay apart. Capabilities
    gate only the app: `HostGuest` is unrestricted.
  - The thrown-message hand-off (`Exported.takeDispatchErrorMessage()`) works
    for the host's exports. A sealed slice keeps its own messages, as a wasm
    guest does.
- **Platform minimums.** The package supports macOS 12 / iOS 15, the oldest
  deployment targets current Xcode accepts (`.v10_15` and `.v13` are
  deprecated), so a host can depend on it at its own minimum. Swift
  Concurrency, `TaskLocal` included, back-deploys that far, and the shared
  modules use nothing newer. WasmKit declares macOS 15 / iOS 18, and SwiftPM
  rejects a product whose minimum is higher than its client's even behind a
  package trait, so the WasmKit engine and its tests moved to
  `Packages/RuntimeWasm`, which depends on this package by path. The root
  package exports `ExampleHost` for those tests.
- **SwiftUI frontend** (§9): ported from Swift-iOS6's Embedded SwiftUI, with
  its backend calls replaced by render IR. Identity is positional, with no
  reflection: each composed view's `body` runs in a scope keyed by its
  parent's scope and its place among its siblings, `@State` takes the next
  slot in its scope, and each node the next node ID. Containers, `if`
  branches, `ForEach` elements (by `id`) and `.id(_:)` open their own scopes,
  so a view behind an `if` doesn't shift its siblings. `@State` is
  observable, and one coalescing listener around the whole evaluation drives
  updates; the result is diffed against the last tree, and only changed
  subtrees go out (§9.5). Navigation follows Swift-iOS6: the path is a list
  of link IDs, and pushed levels re-render live each update. Without key
  paths: `@Environment(Model.self)` (not `\.key`), `ForEach(data, id: {…})`
  (a closure), and `@Bindable` through the generated `Bindings`. Not done
  yet: pickers, menus, sheets, alerts, tab views, grids, gestures beyond
  taps, animation, `GeometryReader`.
- **`GuestExecutor.whenIdle`** runs a handler just before control returns to
  the host, after jobs drain; the frontend sends its updates there, so an
  event, a task and a timer all produce one update.
- **Async wrappers** (§6.2.1) are hand-written, one per contract, in the
  contract modules, under `!EMBEDDED_NO_CONCURRENCY`. Embedded Swift has no
  `any Error` values, so streams are `EventStream<Element, Failure>` (a
  typed-failure `AsyncSequence`) instead of `AsyncThrowingStream`, and
  one-shot calls use `withCallback`, a typed-throws continuation. Its
  continuation and the request lists (`PendingCallbacks`, `EventSubscribers`)
  are classes. As structs kept in a delegate's properties, finishing a stream
  would hold an access to the property while its `onTermination` cleared it,
  which is an exclusivity violation. A stream's consumer side releases it,
  so dropping a stream stops the native work. `LocationError`, `MotionError`
  and `NFCError` gained a guest-side `cancelled` code (hosts never send it),
  like `BluetoothError.operationCancelled` and `NetworkError.cancelled`.
- **Executor hooks are C** (`CRuntime/executor.c`, compiled only under
  `__EMBEDDED_SWIFT__` without `EMBEDDED_NO_CONCURRENCY`). As Swift
  `@_silgen_name` functions they were serialized into `DynamicRuntime`'s
  module, and every module importing it failed to build without
  optimization ("linkage mismatch of function
  'swift_task_enqueueGlobalWithDelayImpl'"), which broke
  `swift build --swift-sdk …wasm-embedded` for the contract modules.
  `guest.py` builds weren't affected. `guest.py` now passes its defines to
  clang too.
- **wasm allocator.** `rt.h` declares two more wasm32 exports, `rt_alloc`
  and `rt_free` (defined in `rt.c` over `malloc`). A wasm host has to place
  `rt_dispatch` arguments and results in linear memory, which the ABI had no
  other way to do, so every wasm host, including a browser host, uses them.
  Native hosts pass their own pointers and never call them.
- **`Permissions`, `Bundle` and `Application`** are built-ins every host
  provides. Unlike `Clock`, the runtime core doesn't implement them: they're
  `@DynamicRuntime` protocols in `DynamicRuntime`, so a host implements them
  like any contract (`PermissionsProxy.register(MyPermissions.self, in:
  native)`). `HostRuntime` registers their descriptors
  (`BuiltinContracts`) at start, so they resolve before the host registers
  an implementation, and calls fail with `.notFound` until it does. Their
  methods throw `RuntimeError`, so a guest can handle a host without them.
  - Contracts in the `org.pureswift.runtime.` namespace get no `rt.contracts`
    record: apps don't declare what every host provides, and a record would
    land in every app that links `DynamicRuntime`.
  - `Bundle` is `AppBundle` in Swift, so a host that imports Foundation can
    still write `Bundle`.
  - `Permissions` takes a `Capability`, which travels as its raw string. A
    host reports `.denied` for capabilities the app's manifest doesn't
    declare.
  - The delegates take their object first, like the provider contracts'
    (`didChangeState(_:state:)`), and `ApplicationState`'s raw values match
    `UIApplication.State`.
  - **`openURL` answers at once.** Every platform but iOS knows at once
    whether it could open a URL, and an answer through the delegate would
    never come from a host that has only the default.
  - **The frontend owns an `Application`,** made before the first tree, so
    a URL the app is opened with is held until an `onOpenURL` appears,
    rather than going to whichever `Application` the app made first.
  - **The screen's switch is the app's, and the frontend counts views.**
    `HostApplication` keeps it awake while any `Application` asks and the
    app isn't in the background.
- **Contracts are class-bound** (`protocol BluetoothCentral: AnyObject`). Embedded
  Swift only supports existentials of class-bound protocols, and contract
  parameters such as `BluetoothPeripheral` are existentials. The macro reports a
  missing `AnyObject` with a fix-it. The design's examples omit it.
- **Raw string types.** A contract can declare a `RawRepresentable` type with
  `String` raw values, such as `BluetoothUUID`; it travels as its `rawValue`.
  A macro only sees syntax, so generated code calls `_rtEncode` and
  `_rtDecode…` by name and the compiler picks between each contract's overloads
  and the generic ones in `DynamicRuntime`. A method returning such a type must
  be declared `throws` (anything else is a compile error), and an invalid
  string throws `RuntimeError.thrown`. An invalid callback argument fails the
  incoming call the same way.
- **wasm2c shim.** A host with no slice for its platform translates
  `App.wasm` with WABT's wasm2c. `Scripts/wasm2c-shim.py shim` generates
  the import shim from `rt.h`, and `build` translates, compiles and seals
  the result into a `libapp.a` with the same three exports, the same `rt_*`
  imports and the module's `rt.abi`, `rt.contracts` and `rt.manifest`
  sections, so a host links it like a slice.
  - **`slice` makes a Linux slice, `libapp.so`,** for a bundle with no
    native slice for an architecture: a Linux device has no compiler, so
    this runs where a bundle is built or distributed. `slice --bundle`
    adds it to the bundle: the library, the target in `RTTargets`, and
    `CodeResources` for the files as they now are.
  - The library passes the checks `guest.py` makes of a native one
    (`check_shared`), so a runner loads either. That rules out compiling
    against a libc: built with Ubuntu's headers, the same sources leave
    `__sigsetjmp`, `stderr`, `mmap`, `pthread_mutex_lock` and 12 more
    undefined, hold a `jmp_buf` and a mutex of glibc's sizes, and have
    thread-local storage.
  - So the module, wasm-rt and the shim are compiled freestanding, with
    the package's Swift toolchain, for the triple and flags of the
    target's native slice, and the same support files are sealed in
    (`armv7-eabi.c` for 64-bit division and conversions). Each libc header
    they include is a one-line file including
    `Scripts/support/wasm2c-freestanding.h`, which declares the libc set
    and defines the rest:
    - `calloc` and `realloc` on `malloc`, each block carrying its size;
    - wasm-rt's memory from `malloc` (`WASM_RT_USE_MMAP=0`);
    - no locks and no thread-local storage (`-D_Thread_local=`): the guest
      has one thread;
    - `setjmp` as the compiler's `__builtin_setjmp`, with a trap's reason
      carried beside it, since that resumes with 1. The toolchain's clang
      has none for arm64 ("not supported for the current target"), so
      there the two are a few lines of assembly;
    - rounding as builtins, which are instructions on arm64 and x86_64.
      VFPv3 has none, so on armv7 `floor`, `ceil`, `trunc` and `rint` are
      written out, and agree with libm bit for bit on 4 million inputs;
    - `clock_getres` as one nanosecond, and nothing printed: wasm-rt's
      report of a failed allocation is lost.
  - The generator reads each `RT_IMPORT` and relies on one rule of `rt.h`:
    every pointer parameter is followed by its count. Pointers become
    bounds-checked copies (output arrays are copied in, then back), so a
    call back into the guest that grows its memory can't leave the host
    holding a stale pointer. `rt_method_decl` arrays and their strings are
    converted from the guest's 16-byte layout.
  - `rt_dispatch` places its slots in guest memory with the module's
    `rt_alloc` / `rt_free`. Each export calls the module with its own trap
    target and restores the outer one after, since the guest can call the
    host, which can call the guest again. A trap returns `RT_ERR_THROWN`
    and is written to stderr; the module stays usable.
  - wasm-rt is built with explicit bounds checks and stack depth counting,
    so it installs no signal handlers in the host's process.
  - WASI preview 1 is minimal: stdout and stderr (`RT_WASM2C_WRITE`, which
    a host can define to log), clocks, randomness, empty arguments and
    environment, no files. `proc_exit` traps. A module importing anything
    else is rejected when the shim is built.
  - w2c2, which the Darwin packager's design also names, generates a
    different API; the shim targets WABT's only.
- **Manifest stage** (§7.1–7.3). `App.swift` defines `let app = App(…)`
  with the `AppManifest` library: full Swift for the build machine, no
  Foundation, no dependencies. `guest.py` (`Scripts/manifest.py`) compiles
  it with the library into a throwaway executable and runs it, which prints
  the manifest as JSON with sorted keys, as SwiftPM does with
  `Package.swift`. On macOS it runs under `sandbox-exec` with no network
  and no writes outside its temporary directory; on Linux under `unshare
  --user --net` when unprivileged namespaces are allowed (no network, but
  writes aren't confined), otherwise unsandboxed with a warning.
  - Checks: reverse-DNS `id`; a 1–3 part `version`; a positive `build`;
    every `.localized` key in each language's
    `resources/<language>.lproj/Manifest.strings`; capabilities against
    the contracts' (missing is an error, unused a warning); each platform's
    minimum against its slices' (`ios-arm64`: 13.0; `macos`: 10.15); known
    platforms, no duplicates, Android's `targetSDK` ≥ `minSDK`; an icon
    (a warning without one).
  - Without `--target`, the bundle has the manifest's platforms, leaving out
    targets past their last OS (`ios-armv7` stops at iOS 10.3).
  - `RTCapabilityUsage` maps each capability to its usage text's key in
    `Manifest.strings`. A written-out usage text gets the key
    `RTCapabilityUsage.<capability>`, added to the bundle's copy of every
    language's file. `CFBundleDisplayName` is the development language's
    name, and `RTDisplayNameKey` its key.
  - Every slice embeds the same JSON as `rt.manifest`: a Mach-O section
    (`ld -r -sectcreate __DATA __rt_manifest`), an ELF section added with
    `llvm-objcopy`, or a wasm custom section. The sealed-slice checks read
    it back.
  - With `--manifest`, the flags override its fields, except
    `--capability`, which is an error: capabilities need usage texts.
- **Method keys:** the base name, `:` for the first parameter, then
  `label:` per later parameter (`connect(_:timeout:)` → `connect:timeout:`,
  `replaceSubtree(_:_:)` → `replaceSubtree::`). See `RuntimeABI.MethodKey`.
- **Method kinds:** a static method returning `Self` or `Self?` is a
  constructor (`Self?` can fail, with a null result); any other static
  method is `RT_METHOD_STATIC`.
- **Dispatch indices** count instance methods and static methods
  separately, in declaration order.
- **Identity:** exporting the same Swift object as the same interface again
  reuses its context, and `rt_same` treats two objects with the same guest
  and context as one object. Handles stay non-unique, as in the design.
- **Throws:** contract methods may use `throws` or `throws(RuntimeError)`.
  Proxies throw `RuntimeError`; a failed call from a non-throwing method
  traps.
- **Metadata (§10).** The macro emits each contract's record with
  `@used @export(interface) @section(...)` into `__DATA,__rt_contracts`
  (Mach-O) or `.rt_contracts` (ELF), chosen by `objectFormat(...)`.
  `@export(interface)` stops Embedded Swift from emitting the record again
  in every importing module. Swift can't emit wasm custom sections, so
  `guest.py` copies the records from an ELF build into `App.wasm`'s
  `rt.contracts` custom section. `rt.abi` comes from `rt.c`, through
  module-level assembly on wasm.
- **`List`** is built into `RuntimeCore`; its descriptor lives in
  `RuntimeABI.BuiltinContracts`.
- **Embedded constraints met:** no key paths, no existentials of non-class
  protocols, no generic code on `AnyObject` values (identity uses `===`),
  and `String` comparison links `libswiftUnicodeDataTables`.
- **Files (§7.9).**
  - **WASI has no files.** §3.3 gave wasm guests preopened directories;
    the `Files` contract replaces them, so one API serves native slices,
    which have no file functions, and browsers, which can't block.
  - **The host side is shared and has no Foundation.** `HostFiles` is the
    contract over `open`, `pread`, `rename`, `readdir`; a host gives it
    the directories' paths. It's in `RuntimeHost`, which now depends on
    `DynamicFiles`.
  - **Every operation is asynchronous**, also for a host that could
    answer at once: work runs on a serial queue and answers on the main
    thread. A host passes `deliver` when its main loop isn't the main
    dispatch queue, and tests pass closures that run at once.
  - **`didFail` carries a code and no message**, unlike the draft. The
    guest's `FileError` is an enum to switch over, with nowhere to keep
    one.
  - **Confinement is by resolved path.** The deepest part of a path that
    exists is resolved, and must still be inside the directory, so a
    symbolic link out of it is refused for reads and for writes.
  - **A replacing write** is a temporary file beside the target and a
    `rename` over it.
  - **Listings sort by UTF-8 bytes**, so every host gives the same order.
  - **`FileManager` collides with Foundation's** where both are imported:
    host-side Swift writes `DynamicFiles.FileManager`.
- **Media players (`Contracts/MediaPlayer.md`, `Contracts/NowPlaying.md`).**
  - **The player design's proposals were taken as they stood,** and its
    seventh question answered by the second design: background playback
    is in.
  - **The guest works out the time.** The host reports a position, a
    timestamp on the guest's clock and a rate; `currentTime` is exact
    when read, and changes for views only at each report.
    `times(every:)` needs nothing more from the host: it's a timer on the
    guest's clock.
  - **The shared host finds every source first,** through
    `HostFiles.path(of:path:)`, which is what the documents design put
    there for this: a picked document plays with no method of its own.
  - **The host answers the system's buttons it can,** on the engine, and
    marks the pause it caused as the user's. Only next and previous cross
    to the guest.
  - **The app never reports elapsed time.** What the system shows as
    playing is what the app said plus what the host knows of the player,
    sent at each change of state.
  - **One now-playing player, the one last described.** Its identifier is
    kept beside the weak reference, so releasing it still clears what was
    shown.
  - **`AudioPlayer`'s closures don't own it:** they hold it unretained,
    since it owns the media player they're set on.
  - **A pause is said once per reason.** An engine that reports the same
    state twice isn't passed on.
  - **Tags are a contract of their own,** since a library reads them
    without a player, registered by `HostMediaModule`, so a host that uses
    the shared module has it and answers `unavailable` until its platform
    reads tags. Tags travel as key and value strings in one array; the
    guest keeps four reads with the host at a time.
  - **Tracks are the player's.** Its delegate lists them after the file
    loads and whenever the choice changes, whoever made it, and a new
    load clears them.
- **Text editing (`Contracts/TextEditor.md`).**
  - **`TextEditor` is in `DynamicText`, not the frontend,** which the
    design proposed. An app's `rt.contracts` lists every contract of the
    modules it links, and `AppCompatibility` refuses an app that lists one
    the host lacks. With the view in `DynamicSwiftUI`, every SwiftUI app
    listed the three text contracts: `ExampleUI` and `ExampleMedia` did,
    and no host has them. Focus and the keyboard's modifiers stay in the
    frontend, since they need no contract.
  - **Reads are synchronous.** `length`, `text`, `substring` and the line
    calls answer from the text view's storage, on the main thread, as
    `identifier()` does. Only files and searches answer through a
    callback.
  - **Positions are UTF-16 units,** `Int32` on the wire. The shared host
    clamps them and moves them out of surrogate pairs before an engine
    sees them, by reading the two units around one.
  - **The shared host decides where the selection goes** after the
    guest's edit (`TextPositions`), and says it once: an engine's own
    idea of it isn't reported in between.
  - **A buffer's first text is taken in silently.** A view may be the
    first to use a buffer, in the middle of an update, and what the host
    reports back then mustn't count as a change. The guest converts the
    line breaks of that text itself, so `length` is right before the host
    has it.
  - **`TextEditor(text:)` keeps a buffer of its own** and copies the whole
    text into the binding after each edit. What it pushes to the host
    isn't written back.
  - **`HostFiles.snapshot()`** is new: `Files`' whole-file read and write
    with the grants as they were, for a contract that works off the main
    thread. A text's load and save use it, so a picked document needs no
    method of its own.
  - **A load holds the text weakly.** A load that another replaced, or
    whose buffer was released, answers `cancelled` when its file work
    comes back.
  - **`MemoryTextEngine` is the default,** not an error: a host with no
    text view still holds, edits, searches and saves a guest's texts.
  - **Case folding is per UTF-16 unit,** from the standard library's
    lower-case mapping where that's one unit. No regular expressions.
  - **`TextSelection` has no case for several ranges:** `RangeSet` needs
    macOS 15, and an editor here has one selection.
- **Clipboard (`Contracts/Clipboard.md`).**
  - **No type from another contract's module.** `image(to:)` gives a
    `PasteboardImageType` and not the documents module's `ContentType`,
    which the design had: linking that module would have put the document
    pickers in every copying app's `rt.contracts`. The module depends on
    `DynamicFiles` alone, for `FilePath`.
  - **A copy's completion handler is optional,** and the `async` forms
    share the names. In a synchronous action the plain call drops a
    failure; in `async` code the same call is the `async` one.
  - **The bytes say what an image is,** on the way in and on the way out:
    the type a guest or a platform gives is ignored.
  - **File errors are folded into four:** not permitted and read-only are
    `notAllowed`; missing, a folder and a bad path are `invalidData`.
  - **A platform's completion is heard once.** The shared host drops a
    second answer, since a guest's callback takes one.
  - **`MemoryClipboard` is the default,** not an error: on a host with no
    clipboard, copy and paste work inside the app.
  - **`textSelection` is a modifier with nothing behind it:** no contract
    and no event. It's in the frontend.
- **Secrets and sign-in (`Contracts/Secrets.md`).**
  - **Two modules, each depending on `DynamicRuntime` alone,** so an app
    that keeps a password declares one contract and not the other's.
  - **No stand-in store.** Without a `SecretStore`, `HostSecrets` fails
    every call with `unavailable`. `MemorySecretStore` exists for tests
    and is never chosen by the shared host.
  - **A store is called off the main thread, in order,** on one serial
    queue: a keychain call can block on the user. The store is
    `Sendable`; the callback stays on the main thread.
  - **Limits are the contract's, not the platform's:** 255 bytes of key
    and 16 KB of value everywhere, checked before a store sees them.
  - **A string is its UTF-8,** and a read of bytes that aren't is
    `invalidData`, decided in the guest.
  - **The host gives the redirect.** `scheme:/path` by default; a
    presenter overrides it, as a browser host must. A redirect is
    accepted when it begins with what the presenter gives for a declared
    scheme and no path.
  - **A sign-in is numbered,** so a presenter's completion after a
    cancel, or for a page before, is told from the current one and
    dropped.
  - **Cancelling answers first.** The guest gets `canceledLogin` at once
    and the presenter is told after: a presenter that never completes
    can't leave the app waiting.
  - **`authenticationSchemes` needs no capability,** and each scheme
    must be lower case with a dot, which no scheme of the web's has.
- **Calendar events (`Contracts/Calendars.md`).**
  - **Events cross as records with getters,** read whole into a value as
    they arrive, as the model store's records are. A month is some
    hundreds of calls. A save goes the other way: a record the host
    makes, filled in by setters, identity included.
  - **A `CalendarStore` works in the guest's values,** `Event` and
    `RecurrenceRule` among them, not in the wire's strings: a host over
    EventKit never parses a rule.
  - **Access is the store's own,** capped by the manifest's level, with
    a permission provider for the built-in `Permissions` beside it.
  - **Write-only learns nothing.** A save by an app with that level
    gives back the event with no identifier, and it can't name an event
    to change or remove.
  - **The shared host looks an event up before changing it:** to refuse
    a calendar that can't be written, a rule changed for one occurrence,
    and to give an occurrence to an event saved without one.
  - **An all-day event is rounded out to UTC days** on its way to a
    store, whatever a guest gave.
  - **`MemoryCalendarStore` expands rules by days,** with integer
    arithmetic on `CivilDate`, and uses Foundation only to turn a day and
    a time in a zone into a moment. A rule ended by "this and what
    follows" gets an `UNTIL` a second before the occurrence, since a
    rule's text says no finer.
  - **`RecurrenceRule` and `CivilDate` are plain Swift,** with no
    Foundation and no Unicode tables, so they run in a guest.
- **Contacts (`Contracts/Contacts.md`).**
  - **The calendar's shape, again:** records with getters read whole into
    a value, a record filled in to save, a store of the system's behind a
    `ContactDirectory` that works in the guest's values, and access that
    is the store's own.
  - **A contact is eleven calls to read.** The nine parts of a name are
    one array in a fixed order, each list of labelled values is two, and
    addresses are seven strings apiece in one.
  - **`displayName` is the store's.** A `Contact` carries it read-only,
    it doesn't cross on a save, and a directory sets it with `named(_:)`.
    A contact with only that in it is empty.
  - **Writing is a setting of the host's,** from the manifest, not a
    level of access: `access` says what the user granted, and a write by
    an app that declared reading alone is `notAuthorized`.
  - **Limited access needs nothing here.** The platform's store is then
    the contacts the user chose.
  - **The shared host looks a contact up before changing it,** so a save
    of someone gone is `notFound` on every host.
  - **`MemoryContactDirectory` finds by the start of a word,** of any
    part of a name and of an email address, one word at a time, and lists
    by family name. A platform's own search does more.
- **Transfers (`Contracts/Transfers.md`).**
  - **A module of its own,** not methods on `HTTPSession`: a transfer
    outlives the guest object that started it, two hosts implement
    `HTTPSession` themselves, and naming a file in `DynamicNetworking`
    would make every app that fetches a page link `Files`.
  - **The host keeps the rules; an engine moves bytes.** A download goes
    to a part file of the host's and is renamed into place, or copied
    across volumes, when the server said yes. The records are a JSON file
    at `HostTransfers.storagePath`.
  - **Two engines:** `engine` for transfers that run while the app does,
    `backgroundEngine` for those carried on. A host with no second one
    refuses them; it doesn't run them in front.
  - **The frontend's conditional views were fixed** on the way: an `if`,
    `if`/`else`, builder loop and `.id(_:)` each have their position's
    scope before their branch's, as `ForEach` has. Two side by side shared
    node ids before.
- **Environment values and split views (`Environment.md`).**
  - **`@Environment(.colorScheme)`:** Embedded Swift 6.4 still refuses
    key paths, so a value is a static member of `EnvironmentValues.Key`.
    A port changes `\.` to `.`.
  - **Values are found where they're read,** since a view's properties
    can't be listed: in the innermost body being evaluated, once per
    update, or, in an event's handler, in the view whose body made the
    handler. A handler now runs with that view's context.
  - **The contract's new method tells the guest what the renderer
    draws.** No answer from `environment()` (its default, for hosts that
    conform to `Renderer` themselves) is a renderer from before version
    2, and a split view is sent to it as a `NavStack`.
  - **A list's selection is a row's tag,** the hash of its value, as a
    `tag` modifier, not its node ID: a lazy row's ID isn't known until the
    host asks for the row.
- **Maps (`Contracts/Maps.md`).**
  - **The map is a node, and the contract is small.** A `Map`'s camera,
    content and selection go out in the IR, and the user's moves, picks
    and presses come back as events. `Maps` only says whose maps they are,
    and makes an app that links `MapKit` declare `.network`.
  - **A module's own container.** `_RenderContainerView` renders a view's
    content as a node's children, with tagged picking as
    `List(selection:)` has and handlers for the node's events, so a module
    outside the frontend can add one.
  - **The modifiers are environment values,** an app's own key, so
    `mapStyle`, `mapControls` and the rest can come after other modifiers,
    as in SwiftUI.
  - **An app's own environment keys are named by a class.** In an
    Embedded guest, `ObjectIdentifier` of a struct key's metatype didn't
    tell keys apart, so `MapKit`'s settings never reached the map. A key
    is now named by `EnvironmentKeyToken<Key>`, a class, as tags are by
    `TagBox<Value>`. This fixes keys from the environment values work.
- **Images (`Contracts/Drawing.md`).**
  - **The image part of `Drawing` came first, alone.** An image viewer
    needs an image the host decodes, from a file the user picked, drawn at
    the size it's shown, in a view that zooms, and nothing else of the
    design.
  - **`Image` stays in the frontend,** and `DynamicDrawing` adds its
    sources. With `Image` in `DynamicDrawing`, every SwiftUI app would
    have declared the drawing contracts, as `TextEditor` would have the
    text ones. This reverses a decision of the first review; the second
    approved it.
  - **No pixel crosses.** The host reads the file through `HostFiles`, so
    a document's access is the image's, and decodes for the size the node
    covers, rounded up to a power of two and capped by the image's own
    size, its `maxPixelSize` and the host's `maximumSide`.
  - **Embedded Swift can't cast an object back to its class.** `Image`
    held its host image as `AnyObject`, and `DynamicDrawing` read it back
    with `as?`. It compiled for the guest and failed there at run time;
    the macOS tests, which aren't Embedded, passed. `Image` now holds an
    `any _HostImageOwner`, a protocol of the frontend's, and calls it.
  - **The frontend holds what a tree shows.** An `Image` made in `body`
    is released when `body` returns, so `ViewGraph.retain` keeps each
    host object the last tree sent names, and a lazy row's until the row
    is fetched again or its list goes.
  - **Zooming stays in the host.** `ScrollView.zoomable(_:scale:)` sends
    the range and the scale, and the host reports the scale when a
    gesture ends.
  - **The canvas records, and the host replays.** A drawing is one call's
    bytes: the context keeps the transform and the path, so building a
    path never crosses, and the host replays the drawing into a renderer
    of its own choosing, through `RuntimeDrawing`'s own protocol rather
    than Silica's, whose package would bring every backend's dependencies.
  - **A shape of the app's own is found through `Shape`'s associated
    `_Path`,** which `DynamicDrawing`'s `Path` fills in: the frontend can't
    name the module that draws.
  - **The guest has its own trigonometry,** since a slice can't call libm.
- **Photo library (`Contracts/Photos.md`).**
  - **Three ways to the user's photos, in two modules.** Adding and
    browsing are `DynamicPhotos`. Being given one is the photo picker,
    which is `Documents`' so that an app which only picks links nothing
    of the library and declares none of its contracts.
  - **Adding a method to a contract others implement.** `pickPhotos` has
    a default that asks the file picker, and so has `DocumentPresenter`,
    so a host that implements either itself still compiles and does the
    same. It made `Documents` version 2 until 2026-11-23, when every
    contract went back to version 1: none is public yet, so no app or
    host depends on an older one, and a guest no longer asks whether the
    host has a method.
  - **Nothing lists the library.** A fetch crosses as an object with a
    count; its assets are asked for a range at a time, with a callback,
    and come as seven strings apiece in one array. The shared host holds
    the fetch's identifiers and reads a page's assets off the main
    thread.
  - **An asset is a value and an identifier.** The host draws it: a
    `Photo` node carries the identifier, and the shared host has no part
    in drawing.
  - **An original is a grant in `HostFiles`,** as a picked document is,
    made when the guest asks and revoked when it lets go. The store is
    told then, to remove the copy it made.
  - **The level is a setting of the host's,** from the manifest, as
    writing is for contacts: an app that declared adding alone has
    `addOnly` at most and isn't told which asset it added.
  - **`addOnly` is also where a platform starts** when adding needs no
    leave, as on Android. For an app that declared browsing, asking then
    still asks.
  - **A photo is known by its first bytes,** not its name
    (`PhotoFileFormat`), before a store is given it.
  - **Deleting is a closure the host sets,** not the store's, since the
    system's question is shown from the main thread on Android.
- **Camera (`Contracts/Camera.md`).**
  - **The media player turned round.** No frame crosses: a node carries
    the camera's identifier for the preview, a capture is a file at a
    path the guest names, and the delegate reports what happened whoever
    caused it.
  - **Requests have numbers,** as the player's seeks have: a photo and a
    recording are each answered once with the number they were asked
    with, whatever an engine does.
  - **The shared host keeps the rules,** and an engine only does what
    it's told: one camera on, one photo, one recording, sound only with
    two leaves, zoom inside the range, and the camera off while the app
    isn't in front.
  - **A file's folders are made before an engine sees its path**
    (`HostFiles.makeDirectories(aboveFile:)`), since the platform writes
    the file, not `Files`.
  - **The microphone is a capability no contract requires.** The camera's
    contract may use it, which the packager knows
    (`OPTIONAL_CAPABILITIES`), and the host refuses sound without it.
  - **A recording's time is the guest's clock's.** The host says when it
    began, the guest works out how long it has run when asked, and tells
    views once a second with a timer of its own.
- **Background tasks (`Contracts/BackgroundTasks.md`).**
  - **No new entry point.** A background start is `rt_main`, as any start
    is, and the host's renderer waits for a window. A slice keeps its
    three exports, which `guest.py` checks it has exactly.
  - **Runs and activities are numbers,** not objects: what notifications
    taught about a host reading back the guest's objects.
  - **Embedded Swift has no `MainActor` and no untyped `throws`.** The
    `async` handler is generic over its error, and is `nonisolated(nonsending)`
    so it runs where it's started. In a guest that's the one executor; in
    a host build, where tests run this code, the task is put on the main
    actor, since Swift's own executor would run it on another thread.
  - **And no weak references,** so the scheduler can't hold an activity
    weakly to end it when it's let go. The activity owns a small state
    object the scheduler knows of only while the activity is open.
  - **The guest says who its delegate is with every handler** and every
    activity. Saying it once left a host that had started over deaf.
  - **A repeating request is the shared host's to ask again.** Apple's
    scheduler runs a request once, and the app is started afresh for the
    run, so the intervals are kept in a file.
  - **A request names its task's kind,** and one that names the manifest's
    task as the other kind is `notDeclared`: the platform was told
    something else about it.
- **Notifications (`Contracts/Notifications.md`).**
  - **A host can't cast what the guest hands back.** A record the guest
    made reaches a host method as the guest's proxy, so the host reads it
    through the contract. The design had records the host would read by
    their fields: the record gained methods that say its trigger, and
    categories became calls on `Notifications` between `beginCategories`
    and `endCategories`, with no object. The first test run found it.
  - **Sound, importance and buttons are a category's,** not a
    notification's as Apple has them: Android fixes them per channel, and
    a category is the channel there.
  - **Push is a second contract,** `PushNotifications`, so an app's
    contract list says whether it uses push. The packager then requires
    `remote` in the manifest, and the shared host refuses to register
    without it.
  - **One permission status type.** Settings carry a `PermissionStatus`,
    the built-in `Permissions` contract's. That contract's `status` is
    synchronous and iOS's isn't, so the shared host keeps the last answer.
  - **Requests are checked in the shared host,** before any presenter:
    Foundation's calendar says whether calendar parts ever match. A time
    the clocks skip is the next one they show that day, but 29 February
    isn't 1 March: the matching is strict about the day and lenient about
    the time.
  - **The host's objects live as long as the process.** The guest's
    centre keeps the ones it first asked for, so a reset empties them and
    doesn't replace them.
  - **`RuntimeNotifications` uses Foundation,** for the calendar.
    `RuntimeHost` still doesn't.
  - **Nothing runs the guest in the background.** Every button opens the
    app, and a push with data only doesn't reach a closed app.
- **Documents (`Contracts/Documents.md`).**
  - **A picked document is a directory.** `FileDirectory` became a struct
    with a raw value, so a host can hand out values of its own (256 and
    up) beside the app's five. `Files`, its rules, its errors and every
    contract that takes a directory and a path then serve the user's
    files unchanged. The alternative, a file object with its own read and
    write, would have repeated `Files` and needed a second method in each
    of those contracts.
  - **The grant is an object, and its release is the revocation.** The
    guest's `Document` holds a `DocumentGrant`; when it's released the
    host ends the access. A `FilePath` is a value and can outlive it, and
    then fails with `notPermitted`.
  - **Grants are changed on the main thread and copied per operation.**
    `HostFiles` already copied its file system into each operation's
    closure, so the grant table needs no lock, and an operation that's
    running keeps the grants it started with.
  - **What was picked stays put.** A document's own empty path can't be
    removed or moved, where a directory's empties it. Emptying a folder
    the user picked with one call was too easy to do by accident.
  - **A file alone can't always be replaced atomically.** The user may
    give a file and not its folder, where no temporary file can be made
    beside it. `HostFiles` then writes over it in place.
  - **Permission errors have a code.** `EACCES` and `EPERM` are
    `notPermitted`; they were `unknown`.
  - **The shared host side is its own target,** `RuntimeDocuments`.
    `DynamicDocuments` carries the SwiftUI modifiers, so it depends on the
    frontend, and `RuntimeHost` shouldn't.
  - **The modifiers ask for the picker after the view update,** through
    `GuestExecutor.whenIdle`. A host that answered at once changed the
    app's state while its views were being evaluated, and the screen kept
    the old text. The wasm test found it.
  - **Bookmarks are strings the host keeps,** not bytes: a browser's file
    handle can be stored only in the browser's own database.
  - **Files no longer arrive through `ApplicationDelegate.open(_:url:)`.**
    A guest could do nothing with a path outside its container.
  - **Typed throws and `Task`.** A closure written `() throws(FileError)`
    and handed to `Task { }` threw a garbage error value in a host test
    (Swift 6.4.2). An ordinary throwing closure around the same call is
    right. The guest's API isn't affected; it's worth knowing when
    writing tests.
- **Defaults (§7.9).**
  - **Synchronous**, the one app-data contract that is: every platform's
    small key-value store answers at once, `localStorage` included.
  - **Removing is its own method**, and the setters take a value and
    return whether it was kept, where the draft had `nil` remove a key and
    the setters return nothing. A browser's `setItem` can fail at the
    quota, and the guest should hear of it.
  - **`@AppStorage` is in `DynamicDefaults`, not the SwiftUI module.** It
    needs only Observation, where `Binding` lives. In the frontend it
    would put `Defaults` in every SwiftUI app's `rt.contracts`.
  - **`UserDefaults` is the observable thing.** Each key is one observed
    property of one object, and the list of keys another, so every
    `@AppStorage` on a key and every direct read update together.
  - **Typed values are text.** Embedded Swift parses and prints `Double`,
    and a value comes back with the same bits. Parsing is what needed
    `fma` in the slices (§4, finding 4).
  - **`HostDefaults` takes its store from the host** (`DefaultsStorage`),
    since Apple's and Android's own stores are the right ones there.
    `FileDefaultsStorage`, for Linux, rewrites one file atomically at each
    change, sharing the replace-by-rename of `HostFiles`.
- **Model store (§7.9).**
  - **CoreModel is the API, and a dependency.** `DynamicCoreModel`
    re-exports it; the package now depends on CoreModel 2.11.1 or later,
    and guest builds bring swift-embedded-foundation with it (§4,
    finding 10).
  - **A storage can be used before it's open.** `RuntimeModelStorage` is
    made synchronously, so an app's `Query`s can be made with it at
    launch; the contract says operations wait for the open and fail as it
    did. `open` is the same thing, awaited.
  - **An insert merges**, as CoreModel's does: the properties a record has
    are set and the object's others are left. The draft said "replaces".
  - **The contract has what CoreModel can say, and no more.** Expression
    constants carry their attribute type, so a date isn't taken for a
    number; a to-one's ID and a to-many's IDs are constants of their own;
    there's no list of values, since CoreModel's expressions have none
    (its `IN` is membership in a to-many or a substring test, and its
    `BETWEEN` matches nothing). Composite attributes aren't kept: a model
    with one fails to open.
  - **Reading a record is a call per value, two for a zero.** A null reads
    as false, 0 or `nil`, so only a false or a zero needs `isNull` asked
    as well.
  - **`FetchedResults` stops the app on a record that doesn't decode.** A
    collection's subscript can't throw, and there's no entity to return
    in its place. `element(at:)` throws, for code that would rather.
  - **Requests with custom functions are evaluated in the guest**, on the
    whole entity, with CoreModel's evaluator: a host can't call the guest
    for each object.
  - **`RuntimeModelStorage` is a `ModelStorage` only outside Embedded
    Swift**, where a typed `throws` can't witness the protocol's untyped
    one. The methods are the same; CoreModel's own in-memory storage has
    the same gap.
  - **The adapter works over any `ModelStorage`, and leaves it what only
    a backend can do:** migration, atomic batches (`AtomicModelStorage`,
    until CoreModel has a batch requirement), and both sides of a
    relationship. It does the checking against the model, the ordering,
    the answers on the main thread and the change notices.
  - **`didChange` names more entities than a batch wrote to:** also the
    ones its objects' relationships point at, whose other side changes
    with them. A `Query` on a list's to-dos' count would miss an added
    to-do otherwise.
  - **A host's callback is released on the main thread**
    (`MainThreadHeld`). Carried in a closure to another thread, it was
    released there whenever the main thread had finished with it first,
    and that last release tells the runtime, which isn't thread-safe. The
    model store's tests crashed on it; `HostFiles` had the same fault.
  - **The guest's `async` calls run where they're called from**
    (`nonisolated(nonsending)`, on `withCallback`, `RuntimeModelStorage`
    and `FileManager`). In a guest there's one thread anyway. In host-side
    Swift they used to hop to the pool and make their contract calls
    there, beside whatever the main thread was doing with the runtime.
- **Gestures, shortcuts, commands and detents (`Input.md`).**
  - **A drag crosses at most once a frame,** and the host arbitrates
    between gestures as its platform does; pinch stays the scroll view's.
  - **A shortcut is its button's tap:** no key event crosses.
  - **Commands are views,** in a `Commands` node around the window's
    content, so a host that doesn't know it shows the content.
  - **Detents are reported to the `Sheet` node,** which the sheet's
    content knows through its render context.
- **Web views (§9.6).**
  - **A page is a contract object, and the node only places it**, as
    `Surface` and `GLSurface` do. A web view is mostly commands and
    answers (load, go back, run this script, may I follow this link),
    which the render IR has no way to say: its props are state and its
    events have no results. So `WebContent` carries them, with a delegate
    for the page's state, and the `WebView` node has one prop, `page`.
  - **`shouldNavigate` is answered synchronously.** Every engine asks on
    the main thread and can wait, and an async answer would need a
    request to match it to.
  - **The module is its own product**, named `WebKit` in guest builds as
    Apple's is. Inside `DynamicSwiftUI` it would put `WebContent` in every
    SwiftUI app's `rt.contracts`.
  - **`network` is optional for a web view.** `WebContent` requires no
    capability, so bundled HTML needs no `INTERNET` permission. Without
    `network` the host keeps a page off the network and answers a remote
    URL with `WebError.Code.notPermitted`. A contract's metadata can only
    say "requires", so the pairing is a table in `Scripts/manifest.py`,
    which stops the "declared but no contract requires it" warning.
  - **`_RenderNodeView`** is the public way for a module outside the
    frontend to add a node; `WebView` is built on it.
  - **`WebPage` is written against the registrar, without `@Observable`:**
    its properties are read-only to apps, and the macro would generate
    setters and bindings for them.
  - **No retain cycle without weak references.** The host holds the
    delegate, and the page holds the host's object. The delegate is a
    separate object with an unretained reference to the page, which the
    page clears when it's released.
  - **URLs are strings**, as `Link`'s are: guest code has no Foundation.
  - **A browser's methods are added to the contracts, not beside them.**
    Each has a default that does nothing, so the host repos build
    unchanged, and a host says what it really does in `features()`, since
    a guest can't tell a default from support. They were version 2 of
    both contracts, with a constructor that marked the pages whose
    delegates took the new events, until every contract went back to
    version 1 on 2026-11-23. Now every page's delegate takes every event,
    and the guest makes every page with `make(_:dataStore:options:)`.
  - **What would leak if ignored is refused:** `WebPage(configuration:)`
    is nil for a private store, remote content off or scripts off that
    the host doesn't say it does.
  - **A new window's page is made during `newPage`,** so the host makes it
    with the engine's settings for the window. The guest answers nil for
    a page made earlier, which has a view of its own.
- **OpenGL ES (§8).**
  - **One table.** `Scripts/gles2.py` holds the 140 functions, each pointer
    parameter marked with how it's used and how many bytes, and the 301
    constants. It generates the guest's header and the hosts' shim, and
    `wasm2c-shim.py` and `guest.py` import it, so the four can't disagree.
    A test compiles the header against the iOS SDK's `ES2/gl.h`: every
    prototype and constant matches.
  - **Typed constants.** `gles2.h` declares constants as `static const`
    with their GL type, so Swift passes `GL_TRIANGLES` where a `GLenum` is
    wanted without a cast. C code that switches on them defines
    `GLES2_CONSTANT_MACROS` first.
  - **`Surface.identifier()` is an `Int32`**, where the draft said `Int64`:
    a node's int prop is a Swift `Int`, 32 bits on wasm32.
  - **`GLSurface` takes the identifier, not the surface.** The view is in
    the SwiftUI frontend, which doesn't depend on `DynamicGraphics`:
    otherwise every SwiftUI app would list `Surface` in `rt.contracts` and
    need the `graphics` capability.
  - **The shim hands GL the guest's memory itself**, after checking bounds,
    where the `rt` imports copy. GL can't call back into the guest, so the
    memory can't move during the call, and vertex and texture uploads
    aren't copied twice.
  - **One shim for both engines** (`CRuntimeGL`). wasm2c output calls its
    typed functions and it calls the `gl*` symbols (`RT_GL_DIRECT`), so
    the slice links like a native one. WasmKit calls it by index
    (`rt_gl_call`) with a table of GL functions the host looks up, so
    `RuntimeWasm` links against no GL.
  - **A host obligation the design didn't have:** a wasm2c slice that
    draws needs `rt_gl_context_generation` from its host, so the shim can
    forget buffer bindings when a GL context is replaced. Without that, a
    guest could keep an attribute "bound" after a context loss and have GL
    read its offset as a host address.
  - **`glGetString`** results are copied into memory from the guest's
    `rt_alloc` and kept for good, since a guest may hold the pointer.
  - **Not done:** validating a draw's indices and counts against buffer
    sizes (§8.1), the `env.gl3` and `env.webgpu` tiers, and the command
    buffer of §8.5.

## 4. Guest builds

`Scripts/guest.py` reads the package graph (`swift package describe`),
builds macro plugins for the build machine, compiles every C and Swift
target of the guest product with `swiftc` / `clang`, seals each native slice
and links `App.wasm`. Wrappers: `Scripts/build-{wasm,ios,macos,tvos,watchos,visionos,linux,android}.sh`
and `Scripts/build-bundle.sh`.

| Target ID | Triple | Notes |
|---|---|---|
| `wasm32` | `wasm32-unknown-wasip1` | WASI reactor (`-mexec-model=reactor`), debug info stripped, `rt.contracts` added |
| `ios-armv7` | `armv7-apple-none-macho`, stamped iOS 6.0 | Swift-iOS6 setup: `-marm -ffixed-r9`, soft-float helpers from libSystem, `memset_s` / `__cxa_pure_virtual` sealed in |
| `ios-arm64` | `arm64-apple-none-macho`, stamped iOS 13.0 | `-ffixed-x18` (finding 13) |
| `ios-simulator` | arm64 none-macho + `x86_64-apple-macos26`, stamped iOS Simulator 13.0 | fat archive; arm64 `-ffixed-x18`; x86_64 objects restamped before sealing (finding 1) |
| `macos` | arm64 none-macho (11.0) + `x86_64-apple-macos14` stamped 10.15 | fat archive; arm64 `-ffixed-x18` |
| `tvos-arm64`, `visionos-arm64` | `arm64-apple-none-macho`, stamped tvOS 13 / visionOS 1 | `-ffixed-x18` |
| `watchos-arm64` | `arm64-apple-none-macho`, stamped watchOS 6 | arm64 watches only; `-ffixed-x18` |
| `linux-arm64`, `android-arm64-v8a` | `aarch64-none-none-elf`; `aarch64-unknown-linux-gnu` for concurrency | see finding 7 |
| `linux-armv7` | `armv7-none-none-eabi`, `-mfloat-abi=hard` | armhf |
| `android-armeabi-v7a` | `armv7-none-none-eabi`, `-mfloat-abi=softfp` | |
| `linux-x86_64`, `android-x86_64` | `x86_64-unknown-none-elf`, CPU `nehalem` (x86-64-v2); `x86_64-unknown-linux-gnu` for concurrency on an x86_64 Linux toolchain | see finding 7 |

Every native slice is one `ld -r` object: in `libapp.a`, or for Linux
linked into `libapp.so` (below). Only `rt_main`,
`rt_dispatch` and `rt_finalize` stay global, and the build fails if:
- any undefined symbol falls outside the §7.5 set;
- the slice has glibc-only references;
- an export or the `rt.abi` section is missing.

A Linux slice is `libapp.so`, linked from the sealed object (`ld.lld
-shared -Bsymbolic -z now -z text --hash-style=both --strip-all`), so a
device installs an app without a compiler or a linker (§7.6). It has no
`libapp.a`: the Linux host is the only one that takes these slices, and it
loads them. The sealed object, with its symbols and the guest's debug
info, stays in the build directory as `app.o`. The build fails if the
library:
- names another library (`DT_NEEDED`);
- leaves a symbol undefined outside the §7.5 set, or exports anything but
  the three guest exports;
- doesn't bind as it loads, or has relocations in code;
- runs code as it loads (`DT_INIT`, `DT_INIT_ARRAY`), or has thread-local
  storage;
- lacks the `rt.abi` section, or holds another manifest.

It's stripped: 435 KB for `ExampleApp` on arm64, where a `libapp.a` of the
same object, with its symbols and the guest's debug info, is 991 KB. Its sections aren't
collected (`--gc-sections` saves about 4%), because nothing refers to `rt.abi`.
The Android slices have no `libapp.so`: that host links the slice into a
library of its own.

`App.wasm` is checked for the reactor exports, and for imports outside
`rt`, WASI preview 1 and the GL functions of `gles2.py`. A native slice's
`gl*` references are checked against the same list.
The bundle step:
- with `--manifest App.swift`, evaluates the manifest (below) and runs its
  checks; otherwise validates contract capabilities against `--capability`
  (§7.3);
- writes `Info.plist` (`RTTargets`, `RTABIVersion`, `RTCapabilities`,
  `RTContracts`, and with a manifest `RTPlatforms`, `RTCapabilityUsage`,
  `RTCapabilityOptions`, `RTDisplayNameKey`, `RTIcon`,
  `RTPlatformExtras`);
- writes per-file SHA-256 hashes to `_CodeSignature/CodeResources` (unsigned).

### Findings

Each of these needs a decision, or is verified only as far as noted:

1. **Apple deployment floors.** The toolchain's Embedded stdlib for OS
   triples requires iOS 18 / macOS 14, and it has none for tvOS, watchOS or
   visionOS. Embedded code makes no OS calls, so the slices are built for
   `none-macho` (same Darwin calling convention) and stamped with the
   platform at seal time. They link, but haven't run on devices.

   The simulator's linker rejects objects stamped for iOS devices
   ("building for 'iOS-simulator', but linking in object file … built for
   'iOS'"), so `ios-simulator` is its own slice, stamped
   `PLATFORM_IOSSIMULATOR` (7). x86_64 has no simulator stdlib, so its
   objects are built for macOS like the `macos` slice, and `guest.py`
   rewrites the `LC_BUILD_VERSION` of each object and runtime archive member
   to the simulator before `ld -r`: ld won't mix platforms, and `vtool`
   can't grow an object's load commands. Both architectures link into an
   iOS Simulator executable. The arm64 one ran in the iOS 26 simulator
   (`rt_dispatch` with an unknown context returned `RT_ERR_NOT_FOUND`); the
   x86_64 one hasn't run, since Apple silicon simulators run arm64.
2. **watchOS 6 hardware is arm64_32,** for which no Embedded stdlib
   exists. `watchos-arm64` covers arm64 watches only; arm64_32 watches need
   `App.wasm` (wasm2c in the host's packager).
3. **armv7 Linux and Android are different slices.** Linux armhf passes
   floats in VFP registers; Android armeabi-v7a passes them in core
   registers. Checked by disassembly.
4. **armv7 ELF runtime support.** The toolchain has no bare-metal
   compiler-rt for ARM. The slice seals private copies of the integer
   division and 64-bit shift helpers, inert unwind personality stubs, and
   `ceil` (`Scripts/support/armv7-eabi.c`, localized when sealing). The
   `__aeabi_mem*` names are allowed as the EABI spelling of
   memcpy/memset, which glibc, musl and bionic export. The helpers match
   libc results in a host test. They haven't run on armv7 hardware.
   It also seals the conversions between 64-bit integers and `Float` /
   `Double` (`__aeabi_l2f`, `__aeabi_d2lz` and the rest), which VFP has no
   instructions for: `ExampleGL` turned a nanosecond timestamp into
   seconds, and the slice didn't seal. They work on the values' bits, with
   the base calling convention the EABI gives every `__aeabi_*` helper, and
   agree with a 64-bit host's conversions over 32 million values.
   Every ELF slice also seals `fma` and `fmaf` there. The stdlib's parser
   of numbers from text (`Double("0.1")`) calls `fma`, which arm64 has an
   instruction for and x86-64-v2 and armv7 don't; `ExampleDefaults`, which
   reads a `Double` setting, didn't seal for macOS x86_64. The sealed one
   is exact, working on the bits in 128-bit integer arithmetic, and agrees
   with arm64's instruction and with libSystem's `fma` on 114 million
   inputs each (random bits, cancellation, subnormals, overflow, ties).
   Apple slices take `fma` from libSystem.
   Every ELF slice also seals `sqrt` and `sqrtf` (`Scripts/support/math.c`):
   Swift's `squareRoot()` calls `sqrt`, which isn't in the §7.5 set. Each
   compiles to the architecture's square root instruction. Apple slices get
   libm from libSystem.
5. **x86_64** uses the x86-64-v2 baseline (SSE4.2, POPCNT; Android x86_64
   requires it), so `ceil` compiles to an instruction instead of a libm call.
6. **`arc4random_buf`.** The Embedded stdlib calls it to seed hashing.
   It is in the allowed set as "random", but **musl doesn't provide it**
   (1.2.5). On a musl distro the runner has to define it, and export it
   for the `libapp.so` it loads. `ExampleGL`'s `libapp.so` did load under
   musl in Alpine 3.22 with a host that doesn't, but only because Mesa had
   brought `libbsd` into the process, which has one. A runner's own
   definition is found first, so it shouldn't leave this to chance.
7. **Concurrency.** Every slice links the Embedded concurrency runtime, and
   `GuestExecutor` supplies its executor hooks (§5.4). Native slices also seal
   in `Scripts/support/concurrency.c`: the runtime calls a little libc outside
   §7.5 on paths a guest never takes (fatal-error printing, the replaced
   cooperative executor's sleep), and references Swift functions that only a
   dead-stripping link removes, which a relocatable seal can't do on Mach-O.
   The runtime libraries are linked without their debug info (2.6 MB of DWARF
   in the ELF one). The runtime adds about 125 KB to an arm64 Mach-O slice
   and 200 KB to an ELF one. Apple slices may reference the stack protector,
   which libSystem provides.

   **arm64 ELF.** The toolchain has no `_Concurrency` module or runtime for
   `aarch64-none-none-elf`, and won't load the `aarch64-unknown-linux-gnu`
   module under it ("created for incompatible target", even with
   `-disable-target-os-checking`). So `linux-arm64` and `android-arm64-v8a`
   are compiled for `aarch64-unknown-linux-gnu` when that triple's Embedded
   modules and runtime are available: in an arm64 Linux toolchain, or copied
   from the `swift` Docker image by `Scripts/fetch-embedded-linux.sh` (28 MB,
   into `~/.cache/appruntime/swift-<version>/embedded`, or `RT_EMBEDDED_DIR`).
   The code is the same AAPCS64 code, compiled freestanding, with no TLS, but
   **`os(Linux)` is true** in these two slices and nowhere else. That runtime
   was built for a hosted Linux, so `Scripts/support/aarch64-linux.c` and
   `linux-gnu.c` seal in what libgcc, libstdc++ and glibc would provide:
   - outline atomics (`aarch64-linux.c`);
   - the red-black tree that task groups and task locals use. It was written
     from the textbook algorithm and tested against libstdc++'s `std::set` in
     the `swift` image.
   - `__errno_location` and `stderr`;
   - a private stack protector canary.

   A probe guest's sealed `linux-arm64` slice ran in the `swift:6.4.2` arm64
   image (glibc) under a minimal C host. It ran a task group, a sleep resumed
   by the host's timer, and finished with no live handles. musl and bionic
   haven't been run. Without the copy, these slices are built with
   `EMBEDDED_NO_CONCURRENCY`, and `guest.py` says so. `canImport(_Concurrency)`
   returns true on `aarch64-none-none-elf`, because the module exists for
   other triples, so packages check the define.

   **x86_64 ELF on Linux.** macOS toolchains ship the Embedded concurrency
   module and runtime for `x86_64-unknown-none-elf`; x86_64 Linux toolchains
   ship them only for `x86_64-unknown-linux-gnu`. There, `linux-x86_64` and
   `android-x86_64` are compiled for that triple, as arm64 is: the same
   System V code, with `os(Linux)` true, and `linux-gnu.c` sealed in for the
   runtime's libstdc++ and glibc references (no atomics: x86_64 has them
   inline). The metadata build that reads a product's contracts takes the
   first ELF triple with the module: `x86_64-unknown-none-elf`, then
   `x86_64-unknown-linux-gnu`, then `aarch64-unknown-linux-gnu`. A
   calculator guest's `linux-x86_64` slice built and sealed this way with
   Swift 6.4.1 on Debian 13.
8. **iOS 6** still needs the host's stack realignment on calls into the
   slice, and the Thumb-bit fixup for the prebuilt concurrency runtime after
   the final link (Swift-iOS6's `objcrt_call_aligned` and `thumbfix.py`).
   Both are host jobs.
9. **Package settings** (defines, unsafe flags, conditional dependencies)
   aren't read by `guest.py`; every target is compiled as an Embedded Swift
   library with fixed flags, plus its package's default traits as defines.
   Traits a dependent package sets on its dependencies aren't read either.
10. **CoreModel in a guest.** What `ExampleModel` needed:
    - CoreModel's manifest adds swift-embedded-foundation only when
      `SWIFT_EMBEDDED=1` is in the environment, so `guest.py` reads the
      package graph with it set. Macro plugins are built without it: they
      run on the build machine, where that dependency asks for a newer
      macOS than the package does.
    - Embedded Swift doesn't import `_Concurrency` implicitly, and
      CoreModel's sources don't import it themselves. Every Swift module
      of a slice that has the concurrency runtime now gets
      `-import-module _Concurrency`.
    - swift-embedded-foundation's default trait
      `FloatingPointParsingShims` defines `Float16` parsing, which doesn't
      compile for x86_64 Apple targets. `guest.py` leaves that trait off
      (`GUEST_DISABLED_TRAITS`).
    - armv7 ELF slices seal two more helpers (`Scripts/support/armv7-eabi.c`):
      `__aeabi_ldivmod`, the signed 64-bit division CoreModel's integer
      arithmetic and Foundation's dates need, and `floor`. Both agree with
      a 64-bit host on about 100 million inputs.
11. **Swift 6.4.2's Embedded `-Osize` miscompiles an optional struct** on
    arm64 macOS: one with an `Int`, a `String` and a struct of two
    `Int`s, returned as `Optional`. Found by `ExampleMaps` as a sealed
    slice, where `places.first { $0.id == id }?.name` read a string from
    the wrong place and crashed the view graph's diff. A program of a
    dozen lines does it with no AppRuntime code: a function returning
    `Place?` from a loop, then `?.name ?? "…"`, prints nothing at all and
    exits 0 at `-Osize`, and is right at `-Onone` and `-O`, and without
    Embedded at `-Osize`. Without the inner struct it's right. `App.wasm`
    (wasm32) and wasm2c are right. Guest slices are built at `-Osize`, so
    any app can meet it; `ExampleMaps` reads the name with a loop that
    returns a `String`. Not reported upstream yet, and not tried on a
    newer toolchain, since 6.4.2 is the newest here.

    Decided on 2026-11-22 to keep `-Osize`, after trying the others:
    - **`-O`** crashed every native slice tried, `ExampleNotes` and
      `ExampleMaps` as sealed macOS slices, at launch, while encoding the
      first tree. `App.wasm` was right, and about 3% larger
      (`ExampleNotes`: 479 KB against 465 KB).
    - **`-Onone`** ran `ExampleMaps` as a slice without the workaround,
      at twice the size (4.36 MB against 2.03 MB) and without the
      optimizer's speed. Only that app was tried.
12. **Swift 6.4.2's Embedded `-Osize` broke `SpriteAssets.add(_:)`** in
    the sealed macOS slice of ExampleSprites (arm64, none-macho) once it
    loaded fonts. With each font's index kept in a `(String,
    BakedFont)` tuple, storing the font crashed hashing its name, a
    string made of garbage (a bad pointer in `_StringObject`). Adding
    prints made it go away, so it wasn't reduced. App.wasm under WasmKit,
    host builds, and a program built at `-Osize` for
    `arm64-apple-macos15` with the same modules and font were right.
    Keeping the names and the fonts in two arrays fixed it, and the
    slice passes in `LinkedSlice`. Not reported upstream yet.
13. **The arm64 Apple slices used x18**, Apple's platform register, which
    the kernel may zero whenever the thread is switched out. They're
    compiled for `arm64-apple-none-macho`, which treats it as any other
    register: the macOS slice of ExampleSprites used it in 791
    instructions. On DarwinAppRuntime the game crashed after a minute or
    so of play, in `b2OverlapSensors`, storing through a pointer kept in
    x18 that had become null between two instructions. Tests that run a
    second or two of frames, in `LinkedSlice` too, never lost it.
    `guest.py` now passes `-ffixed-x18` to clang and swiftc for these
    slices, as `-ffixed-r9` for iOS 6. The game then ran for minutes. Two
    functions in the toolchain's prebuilt `libswiftUnicodeDataTables.a`
    still use it (`_swift_stdlib_getMphIdx`, `_swift_stdlib_getScalarName`):
    short, with no calls, so only preemption inside them can lose it.
    Finding 12 isn't this: with x18 reserved, the tuples still crashed.
14. **Embedded Swift 6.4.2 gives a struct one identity per module.** The
    module that declares a struct emits its metadata as a local symbol,
    and every module that uses it emits a weak copy of its own, so
    `ObjectIdentifier(T.self)` differs between them. swift-scene's
    `EntityStore` keys component boxes by it: `ExampleScene` set a node's
    `LocalTransform` in one box and the renderer read another, so every
    node drew at the origin. Host builds have one identity and were
    right. swift-scene #90 makes the
    components apps set (`LocalTransform`, `Parent`, `Visibility`,
    `PhysicsBodyComponent`) `@export(interface)`, as swift-sprite's
    classes are (swift-sprite #73), and `Tools/build-embedded.sh` checks
    their metadata is exported. Not reported upstream yet.
15. **Random numbers never came in the Linux slices.** Under Embedded
    Linux, swift-binary-parsing defines `arc4random_buf` as an empty
    function, a workaround from upstream for C libraries without one. A
    sealed slice binds the standard library's call to it rather than
    libc's, so `SystemRandomNumberGenerator` always gave the same
    number, and `next(upperBound:)` loops forever for a bound that isn't
    a power of two. swift-scene's `ResourceKey(id: .random(in: 1 ... .max))`
    hung `ExampleScene` as a Linux slice on Mesa; its macOS slice and
    App.wasm don't have the stub. PureSwift/swift-binary-parsing#2 fills
    the buffer from `getentropy`, which glibc and musl both have.

### Physics2D benchmark

Box2D's own benchmark scenes, the seven it publishes results for, stepped
by `Physics2D` (swift-sprite's Box2D 3.2 port) natively and as a guest
module, against Box2D's C library. Each run is Box2D's benchmark app's,
with one worker: the scene's capacity, continuous collision, one untimed
step, then steps 1..<n of 1/60 s with 4 substeps. Every engine ends every
scene in the same state as Box2D (a hash of each body's position and
rotation bits, in body order), so the port is bit-exact in wasm too.

On an Apple M4, macOS 27, Swift 6.4.2, 2026-12-07; ms, the minimum of 4
runs (WasmKit: 1):

| Scene | Steps | Box2D C | Physics2D `-O` | Physics2D `-Osize` | wasm2c | WasmKit |
|---|---:|---:|---:|---:|---:|---:|
| joint_grid | 500 | 1195 | 1251 | 1613 | 2800 | 16848 |
| large_pyramid | 500 | 540 | 1138 | 1241 | 2905 | 15276 |
| many_pyramids | 200 | 777 | 1686 | 1976 | 4599 | 23702 |
| rain | 1000 | 3540 | 4669 | 5146 | 9102 | 69797 |
| smash | 300 | 530 | 851 | 952 | 1725 | 8823 |
| spinner | 500 | 1813 | 3614 | 4097 | 7201 | 34165 |
| tumbler | 750 | 569 | 1004 | 1048 | 2214 | 11039 |

- **Native.** `Physics2D` takes 1.05 to 2.2 times as long as Box2D at
  `-O`, and 1.1 to 2.5 times at the guests' `-Osize`.
- **wasm2c** takes 1.7 to 2.3 times as long as the native `-Osize` build.
  It's built as `wasm2c-shim.py` builds a guest: explicit bounds checks,
  no guard pages, clang `-O2`. The module has no `simd128`, as guests
  don't, so `SIMD4<Float>` is scalar code.
- **WasmKit**, an interpreter, takes 4.7 to 7.7 times as long as wasm2c,
  8 to 14 times the native `-Osize` build. A step of `rain` (up to 1,000
  ragdolls) averages 70 ms there, past a 60 Hz frame's 16.7 ms, against
  9 ms under wasm2c.

The module is swift-sprite's `Scripts/build-benchmark-wasm.sh`: the
scenes as a WASI reactor built as `guest.py` builds a guest (Embedded,
`-Osize`, `wasm32-unknown-wasip1`), with `bench_*` exports. Its native
numbers come from swift-sprite's `physics2d-benchmark` (at `-O`, and with
`-Xswiftc -Osize`), and these runners time the module:

    cd Packages/RuntimeWasm && swift run -c release wasm-benchmark <Physics2DBenchmark.wasm> [--repeats 1]
    Scripts/wasm2c-benchmark.sh <Physics2DBenchmark.wasm> --repeats 4

## 5. Tests

- `RuntimeABITests`: signatures, slots, keys, metadata encoding.
- `DynamicRuntimeMacrosTests`: model, expansion shape and contract-rule
  diagnostics.
- `RuntimeCoreTests`: registry, calls, `rt_implement`, finalization and
  re-entrancy, `List`, `Clock` and `ManualClock`, errors, validation.
- `DynamicRuntimeTests`: the example app as a native slice, end to end
  (every wire type, callbacks both ways, throws, lists, identity, capability
  gating, leak check).
- `LinkedSliceTests` (`Packages/LinkedSlice`): a host built like a platform
  host, with AppRuntime's traits off, linked with one app library, which
  the environment picks: `ExampleApp` or `ExampleUI`, as its sealed macOS
  slice or translated by wasm2c (skipped until it's built; see the
  package's manifest). The same tests pass for all four. `ExampleApp` runs
  through the library's exports with no capabilities while the host keeps
  its own; the host's exports belong to `HostGuest`; nothing leaks on
  either side. `ExampleUI` is driven like a player, as in the WasmKit test. With the trait on, the same
  link fails with duplicate `rt_dispatch` / `rt_finalize` under SwiftPM's
  native build system. Swift Build, the default, lists the duplicates but
  doesn't fail the link.
- `Scripts/test_wasm2c_shim.py`: reading `rt.h` and rejecting what the
  generator has no rule for; the generated wrappers; a hand-written module
  and a fake C host for string copies both ways, slots, an out-of-bounds
  offset, a trap after a re-entrant call, and use after traps; rejecting
  unsupported imports. Needs WABT.
  - Linux slices: the module builds as `libapp.so` for the three Linux
    targets and passes `guest.py`'s checks, with none of a libc's own
    names undefined; a module that draws asks for the host's GL; one
    without `rt.abi`, and a target that isn't Linux, are refused; a bundle
    gains a slice, its target and its hashes, and a slice it has isn't
    replaced.
  - The freestanding rounding functions against the machine's libm.
  - With `APPRUNTIME_DOCKER_TESTS=1`, the fake host is built to load a
    library (`-DHOST_LOADS -rdynamic`) and runs each slice in Docker on
    its own architecture, arm64, x86_64 and armv7, the last two emulated:
    the same checks pass, the two traps included. That's the only run of
    `setjmp` in its three forms.
- `RuntimeWasmTests` (`Packages/RuntimeWasm`): the import shim with
  hand-written WAT guests, and the same example app as `App.wasm` (built by
  `Scripts/build-wasm.sh ExampleApp`; skipped without it), including
  `rt.contracts` validation and its async checks: tasks run before
  `rt_main` returns, sleeps resume when the test advances a `ManualClock`,
  and cancellation before and during a sleep. Embedded only: in host tests
  Swift's own executor runs guest code.
- Contract test targets (`DynamicBluetoothTests`, `DynamicLocationTests`,
  …): names, capabilities, keys and signatures of the provider contracts, and
  their async wrappers against fake Swift hosts through `NativeRuntime`:
  permissions, one-shot calls, streams starting and stopping, failures,
  cancellation, and handle and export leak checks.
- `DynamicObservationTests`: tracking, nested tracking, the mask fast path
  and high indices, coalescing listeners, registrars released before their
  observers, `Bindings`, and the macro's expansion.
- `AppManifestTests`: the manifest's JSON for the design's example, left
  out optional fields, escaping and property list values.
  `Scripts/test_manifest.py`: `.strings` parsing, every manifest check,
  default targets, the `Info.plist` keys and usage strings, evaluating the
  example manifest, and on macOS a manifest whose file write the sandbox
  blocks.
- `DynamicUITests`: the IR's byte format: round trips, determinism, payloads
  and IDs, and rejection of every truncation and malformed input.
- `DynamicSwiftUITests`: the frontend against a recording sink: first tree,
  minimal updates, `@Observable` models and bindings, identity behind `if`s
  and across `ForEach` reorders, lazy rows, navigation, the environment,
  appearance; and through `NativeRuntime` with a host `Renderer`.
- `RuntimeWasmTests` also runs the example UI app (`examples/ExampleUI`) as
  `App.wasm` (built by `Scripts/build-wasm.sh ExampleUI`; skipped without
  it), driven like a player: taps, typing, lazy rows, push and pop.
- `DynamicRuntimeTests/AsyncHelperTests`: `EventStream` buffering,
  failure, and termination on finish, cancellation and release;
  `withCallback`; `PendingCallbacks` ordering; `EventSubscribers` fan-out.
- `DynamicRuntimeTests/BuiltinContractTests`: the `Permissions`, `Bundle`
  and `Application` built-ins against fake hosts, calls before a host
  implements them, opening a URL and keeping the screen awake through the
  native runtime, and their descriptors against `BuiltinContracts`.
  `RuntimeHostTests/BuiltinTests`: `Application`'s defaults,
  `HostApplication` opening through its hook and refusing files, and
  keeping the screen awake while any `Application` asks and the app is in
  front. `DynamicSwiftUITests`, against a stand-in `Application`:
  `openURL` and its answer, nested `OpenURLAction`s and a `Link`'s
  `intercepts`, a URL held until an `onOpenURL` appears, `scenePhase`,
  `idleTimerDisabled` counted across views, and a host with only the
  defaults. `RuntimeWasmTests` and `LinkedSliceTests` run `ExampleUI`'s
  System tab on the three engines.
- `DynamicFilesTests`: the file contracts' keys and signatures, `FilePath`,
  and the guest's `FileManager` against a scripted host: what each call
  asks, answers and failures, an answer of the wrong kind, a second
  answer, answers out of order, awaiting, and cancellation.
- `RuntimeHostTests/HostFilesTests`: `HostFiles` on real files in a
  temporary directory: atomic replacement, appends, ranges, the transfer
  limit, sorted listings, attributes, making and removing trees, moves and
  copies, the read-only bundle, paths that would leave their directory,
  symbolic links out of it, names that differ by case, and `temporary`
  emptied at start; then the guest's `FileManager` through `NativeRuntime`
  to those files, with completion handlers and with `await`. The async
  tests run on the main actor, so the guest's calls and the host's answers
  share a thread as they do in a host; they crashed now and then on Linux
  before the callback was released on the main thread and the `async`
  calls stayed on their caller's actor (§3, the model store's notes).
  Both suites also pass on Linux (`swift:6.4-noble` in Docker).
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleFiles`
  against `HostFiles` too, as `App.wasm`, a sealed macOS slice and wasm2c
  output, and check the files it leaves.
- `DynamicMediaTests`: the media contract's keys and signatures, and the
  guest's `MediaPlayer` against a scripted host: each kind of source, what
  a host says it plays, state following the host's reports, the time
  worked out from the clock, observation, settings kept in range and sent
  once, a seek answered once, the end and a failure, a released player,
  what's playing and its buttons, the `VideoPlayer` node and a view that
  keeps its own player, `AudioPlayer`'s loops and delegate, and the
  streams: events to every listener in order, an awaited seek, and ticks
  while it plays. Tags and tracks: the metadata contract's keys,
  `MediaTags` from a host's keys, errors, four reads at a time, a
  cancelled read, durations as decimal text, and tracks listed, chosen
  and cleared.
- `RuntimeMediaTests`: `HostMediaPlayback` over players the test keeps in
  memory and real files, from the guest through `NativeRuntime`: a file
  found before the engine sees it, a picked document and one no longer
  held, a URL's scheme and the network, a host with no players, a `play()`
  that came early, time on the guest's clock, seeks replaced and dropped,
  the end as a pause, the background, a player that plays on and holds
  the app, interruptions and unplugged headphones, what's shown as playing
  and when, the player last described, the buttons the host answers and
  the two it passes on, and a node finding its engine. Tags read off the
  main thread and answered on it, found as a player's file is, the
  platform's default, and an engine's tracks both ways.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleMedia`
  against `HostMediaPlayback`, as `App.wasm`, a sealed macOS slice and
  wasm2c output. Both suites also pass on Linux (Swift 6.4.2, arm64, in
  Docker).
- `DynamicAudioTests`: the audio contracts' keys, signatures and
  capability, `PCMBuffer`'s little-endian whole frames, and the values
  of the states and errors.
- `RuntimeAudioTests`: `HostAudioOutput` over a mixer the test keeps in
  memory and real files, from the guest's `AudioEngine` and `PCMStream`
  through `NativeRuntime`: settings passed on, states sent once each, a
  host with no device, a released engine closing its output, sounds
  decoded off the main thread and answered on it, each reason a load
  fails, a cancelled load, arguments clamped, a voice playing to its end
  after the guest lets it go, a stopped voice, a streaming sound once at
  a time, the voice limit, `playToEnd`, a stream's format and whole
  frames, its low queue asking once, an async write waiting for room,
  and a released stream closing.
- `DynamicTextTests`: the text contracts' keys and signatures, and the
  guest's `TextBuffer` against a scripted host: what it asks, a first
  text sent once, state following the host's reports, a released buffer,
  a load's answers of every kind, a save's format, and where a search
  starts.
- `RuntimeTextTests`: `HostTextStorage` over texts the test types into
  and real files, from the guest through `NativeRuntime`: a text made
  when first used, lines, surrogate pairs, the guest's edits and their
  undo, the selection after each, the user's typing, line breaks on the
  way in, a new text, files in each encoding with and without a mark, a
  file that isn't UTF-8, the platform's own encoding, a text too long, a
  picked document, a load replaced, a released buffer, a save's bytes and
  failures, typing during a save, searching each way, replacing all as
  one edit, the async forms, the node, a buffer first used by its view,
  and a binding with its selection. `TextCoding` and `TextPositions` are
  tested by themselves. `DynamicSwiftUITests` has focus as state and the
  keyboard's modifiers.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleText`
  against `HostTextStorage`, as `App.wasm`, a sealed macOS slice and
  wasm2c output, and check the file it saves. The four suites also pass
  on Linux (Swift 6.4.2, arm64, in Docker).
- `DynamicClipboardTests`: the clipboard contracts' keys and signatures,
  and the guest's `Pasteboard` against a scripted host: an image's bytes,
  looking, what each copy asks, a copy's answer, pasted text and links,
  and a pasted image as bytes and as a file, with answers from a newer
  host.
- `RuntimeClipboardTests`: `HostClipboard` over a clipboard the test
  fills as another app would, and real files, from the guest through
  `NativeRuntime`: an app's own clipboard with no platform, copied text
  and links, looking without reading, pasted text as it is, a refusal, a
  platform that asks first and one that answers twice, what's too large,
  an image from its bytes and from its file, a picked document copied
  from and pasted into, an image pasted as bytes and into a file, and the
  async forms. `DynamicSwiftUITests` has `textSelection`.
  `RuntimeWasmTests` and `LinkedSliceTests` run
  `examples/ExampleClipboard` against `HostClipboard`, as `App.wasm`, a
  sealed macOS slice and wasm2c output, and check the file it pastes.
  The three suites also pass on Linux (Swift 6.4.2, arm64, in Docker).
- `DynamicSecretsTests` and `DynamicAuthenticationTests`: both contracts'
  keys and signatures, and the guest's `Keychain` and
  `WebAuthenticationSession` against scripted hosts: what each asks, no
  secret, bytes that aren't a string, and answers from a newer host.
- `RuntimeSecretsTests`: `HostSecrets` over a store in memory, from the
  guest through `NativeRuntime`: no store, secrets kept by key and
  replaced, keys sorted, the limits on keys and values, a store's
  refusals, work done in the order asked, and the async forms.
- `RuntimeAuthenticationTests`: `HostWebAuthentication` over a browser
  the test plays: a native host's redirect and a browser host's, the
  redirect returned whole, what isn't `https` or declared, a redirect
  that wasn't waited for, one sign-in at a time, a browser that answers
  twice, the app closing the page, a late answer, and a cancelled task.
  `AppManifestTests` and `Scripts/test_manifest.py` cover `.secrets` and
  `authenticationSchemes`.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleSignIn`
  against both shared hosts, as `App.wasm`, a sealed macOS slice and
  wasm2c output. The four suites also pass on Linux (Swift 6.4.2, arm64,
  in Docker).
- `DynamicCalendarTests`: the calendar contracts' keys and signatures;
  rules written as `RRULE` text and read back, with what's kept of parts
  that have no property and what isn't a rule; `CivilDate` against known
  days and round the calendar; events as values; and the guest's
  `EventStore` against a scripted host: access, an event crossing field
  by field, what each call asks, answers heard once, and one listener.
- `RuntimeCalendarTests`: `HostCalendars` over `MemoryCalendarStore`, from
  the guest through `NativeRuntime`: no store, the user asked once, a
  write-only app, calendars and a default that can't be written, an event
  saved, found, changed and removed, a range's order and limits, what's
  refused, all-day events, a weekly rule expanded, each kind of rule's
  days, nine o'clock across a clock change, one occurrence changed and
  removed, this and what follows as a new event, rules that can't be
  held, a burst of changes, and the async forms.
  `AppManifestTests` and `Scripts/test_manifest.py` cover `.calendars`.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleCalendar`
  against `HostCalendars`, as `App.wasm`, a sealed macOS slice and wasm2c
  output. Both suites also pass on Linux (Swift 6.4.2, arm64, in Docker),
  where the time zones are swift-corelibs-foundation's.
- `DynamicContactsTests`: the contacts contracts' keys and signatures;
  labels; a birthday with and without a year, and what isn't one; a
  contact as a value, with names and addresses as the arrays they cross
  as; and the guest's `ContactStore` against a scripted host: access, a
  contact crossing field by field, what each call asks, answers heard
  once, and one listener.
- `RuntimeContactsTests`: `HostContacts` over `MemoryContactDirectory`,
  from the guest through `NativeRuntime`: no directory, the user asked
  once, limited access, an app that declared reading alone, a contact
  saved, found, changed and removed, what a name falls back to, an empty
  contact, someone who can't be changed, the list's order, a search by
  the start of any word, a limit, a burst of changes, and the async
  forms. `AppManifestTests` and `Scripts/test_manifest.py` cover
  `.contacts`.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleContacts`
  against `HostContacts`, as `App.wasm`, a sealed macOS slice and wasm2c
  output. Both suites also pass on Linux (Swift 6.4.2, arm64, in Docker).
- `DynamicPhotosTests`: the photo contracts' keys and signatures; an
  asset as seven strings and an album as four, and what a host sends
  badly; and the guest's `PhotoLibrary` against a scripted host: access,
  adding, a fetch as a count and a window, a fetch forgotten when it's
  released, albums, an original held and let go, deleting, one listener,
  and the `Photo` node.
- `RuntimePhotosTests`: `HostPhotos` over `MemoryPhotoStore` and real
  files, from the guest through `NativeRuntime`: no store, the user asked
  once, a host that adds without leave, an app that declared adding
  alone, a file's format by its first bytes, a photo copied in, what
  isn't one, newest first, pages, a fetch as it was when made, albums,
  limited access, an original read through `Files` and released, one in
  the cloud, deleting, and a burst of changes.
  `DynamicDocumentsTests` and `RuntimeDocumentsTests` cover the photo
  picker: the kinds asked for, what's picked being read-only and not
  bookmarked, one picker at a time, and a host without one.
  `AppManifestTests` and `Scripts/test_manifest.py` cover `.photoLibrary`.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExamplePhotos`
  against `HostPhotos`, as `App.wasm`, a sealed macOS slice and wasm2c
  output, asking for the grid's cells as a host does. The suites also
  pass on Linux (Swift 6.4.2, arm64, in Docker).
- `DynamicTransfersTests`: the transfers contract's keys and
  signatures; codes, option bits, records and what a newer host sends;
  and the guest's `TransferManager` and `Transfer` against a scripted
  host: one object for each transfer, a view told of state and progress
  apart, the end told once, `finished()` for each ending, `all()`, one
  listener, and the async forms.
- `RuntimeTransfersTests`: `HostTransfers` over `MemoryTransferEngine`
  and real files: whole or absent, only a success is a file, pausing and
  going on with a range, a changed file started again, uploads, every
  refusal, where a transfer carried on may go, progress four times a
  second, the next launch, thirty days, the app stopping and the
  notification; and `URLSessionTransferEngine` against a `URLProtocol`
  with no network. `RuntimeWasmTests` and `LinkedSliceTests` run
  `examples/ExampleTransfers`, as `App.wasm`, a sealed macOS slice and
  wasm2c output, with the test playing the server and the system. The
  suites also pass on Linux (Swift 6.4.2, arm64, in Docker), where an
  upload's body can't be seen by a `URLProtocol`.
  `DynamicSwiftUITests` has conditionals side by side, each with its own
  node ids.
- `DynamicUITests` has `RenderEnvironment`: every key both ways, a
  missing key at its default, an unknown one skipped, no bytes as an
  older renderer, and text scales to sizes. `DynamicSwiftUITests` has the
  window's values in views, a change evaluating them again, a subtree's
  values in the IR, an app's own key, `preferredColorScheme`, `dismiss`
  in a sheet, a level and a column, `isPresented` and `isEnabled`; split
  views expanded and collapsed, picking, going back and the selection
  cleared, the columns shown, a link and a stack in a column, a bound
  compact column, and the stack an older renderer gets; and, through the
  native runtime, the values before the first tree and an event after
  it. `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleNotes`
  as `App.wasm`, a sealed macOS slice and wasm2c output, with the test's
  renderer reporting the window and going back, and `RuntimeWasmTests`
  again with a renderer that reports no values and draws no split views.
- `DynamicMapKitTests`: the maps contract's keys and capability,
  `MapProvider` from a host, positions and the camera's payload both ways,
  regions in meters; and a `Map` in the view graph: each kind of content
  and its props, the settings modifiers after others, the user's move
  followed by the binding and echoed back, the app's move, picking a
  marker or annotation and clearing it, taps and long presses only when
  asked for, and content that comes and goes. `RuntimeMapsTests`:
  `HostMaps` from its settings, and the module registering the contract.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleMaps` as
  `App.wasm`, a sealed macOS slice and wasm2c output, with the test
  standing in for the map.
- `DynamicDrawingTests`: the image contract's keys and capability, and
  the guest's `Image` sources through the native runtime over
  `RuntimeDrawing` and real files: nothing read until asked, a size from
  the header, a thumbnail's cap, bytes and pixels, the host's failures, a
  document read through its access and refused once it's let go, and a
  tree that names an image and holds it until a tree no longer does.
  `RuntimeDrawingTests`: sizes rounded and capped, the test decoder's PNG
  and JPEG headers, a header read once, one decode at a time and the
  largest kept, a capped image, `trim()`, a released image's decode
  dropped, and `notPermitted` after a grant is revoked. In
  `DynamicSwiftUITests`, the `image` prop and the images a tree or a lazy
  row holds, `aspectRatio` and `clipped`, and the zooming scroll view's
  props and scale. `RuntimeWasmTests` and `LinkedSliceTests` run
  `examples/ExampleImages` as `App.wasm`, a sealed macOS slice and wasm2c
  output, with the test's decoder over real files and its picker.
  The canvas: the geometry and its trigonometry against libm; `Path`'s
  building, bounds, both fill rules and arcs; a context's recording,
  replayed command by command; a path kept in the transform it was built
  in; named colors light and dark; text and fonts measured; an image by
  its host image; a canvas drawn when the host asks and again when what
  its closure read changes; a shape of the app's own as a canvas; a
  bitmap read back after what was drawn, its state carried on, and made
  an image. The player: a drawing without its header, an unknown command
  skipped, malformed ones stopping it, a long payload's length, a font or
  image the host doesn't have, a font restored, and bitmaps and fonts
  without a backend. `RuntimeWasmTests` and `LinkedSliceTests` run
  `examples/ExampleDrawing` on the three engines.
- `DynamicCameraTests`: the camera contract's keys and signatures, and
  the guest's `Camera` against a scripted host: the device's cameras,
  access and its two questions, starting and failing, a zoom the host
  clamps, the flash, photos answered each to its own, a recording that
  begins, ends and is cut short, views following one once a second, the
  `CameraPreview` node, release, and the async forms.
- `RuntimeCameraTests`: `HostCameraCapture` over a test's platform and
  real files, from the guest through `NativeRuntime`: no platform, the
  user asked once for each, a microphone the manifest didn't declare,
  starting and switching, one camera at a time, an engine that fails,
  release, zoom and flash, where a photo is written and when it's
  refused, a recording on the guest's clock, sound's two leaves, a
  recording ended by stopping and by switching, the background, and the
  system taking the camera.
  `AppManifestTests` and `Scripts/test_manifest.py` cover `.camera` and
  `.microphone`.
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleCamera`
  against `HostCameraCapture` and `HostPhotos`, as `App.wasm`, a sealed
  macOS slice and wasm2c output. The suites also pass on Linux (Swift
  6.4.2, arm64, in Docker).
- `DynamicBackgroundTasksTests`: the background contract's keys and
  signatures, and the guest's `BackgroundTaskScheduler` against a scripted
  host: what a request asks, a task with no handler, lists and
  withdrawals, the system's switch, a run reaching its handler and being
  completed once, a run told it's out of time, activities ended, let go of
  and expired, a host that holds no app, and the `async` forms: a handler
  that returns or throws, one cancelled when time runs out, and a block
  held by an activity.
- `RuntimeBackgroundTasksTests`: `HostBackgroundTasks` over a scheduler the
  test keeps in memory, from the guest through `NativeRuntime`: requests
  checked against the manifest's tasks, the system told how a run went, a
  run that overstays its grace, a run before the app listens, repeating
  requests asked again and remembered in a file across a restart, and
  activities that hold the app until they end or run out.
  Both suites also pass on Linux (Swift 6.4.2, arm64, in Docker).
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleBackground`
  against `HostBackgroundTasks`, as `App.wasm`, a sealed macOS slice and
  wasm2c output, with the test running the task as the system would.
- `DynamicNotificationsTests`: the notification contracts' keys and
  signatures, and the guest's `UserNotificationCenter` against a scripted
  host: settings and what asking passes, a request written into a record
  with each kind of trigger, categories and their buttons, lists and
  removals, how one is shown while the app is in front, responses and
  deliveries through one delegate, a response that waits for a listener,
  push registration and a changed address, awaiting, streams and
  cancellation.
- `RuntimeNotificationsTests`: `HostNotifications` over a notification
  centre the test keeps in memory, from the guest through `NativeRuntime`:
  nothing shown until the user allows it, a refusal that stays, the
  built-in permission as the same one, requests as the centre receives
  them, requests that can't fire, the pending limit, categories set
  together, a notification that fires while the app runs, the response
  that started the app, push with and without the manifest's leave, and a
  centre with no push service. And the triggers' arithmetic: the next
  weekday, a leap day, a year that has gone, a time the clocks skip.
  Both suites also pass on Linux (Swift 6.4.2, arm64, in Docker).
  `RuntimeWasmTests` and `LinkedSliceTests` run
  `examples/ExampleNotifications` against `HostNotifications`, as
  `App.wasm`, a sealed macOS slice and wasm2c output.
- `DynamicDocumentsTests`: the document contracts' keys and signatures,
  content types and their forms on the wire, and the guest's
  `DocumentPicker` and `Document` against a scripted host: one file, many,
  a folder, cancelling, failures, exports that are saved, copied or
  cancelled, bookmarks, the documents an app is opened with as a closure
  and as a stream, awaiting, cancellation, a grant released when its
  document is, and `fileImporter` and `fileExporter` in a view graph.
- `RuntimeDocumentsTests`: `HostDocuments` over a test's presenter and real
  files in a temporary directory, from the guest's `DocumentPicker` and
  `FileManager` through `NativeRuntime`: reading and writing a picked
  file, a read-only one, a folder and what's under it, access ending when
  the document is let go, one picker at a time, a host with no pickers,
  exports, bookmarks and their limit, and documents that wait for the
  guest to listen. `HostFilesTests` covers the grants themselves: a file
  as an empty path, a folder, read-only grants, a link out of a folder,
  directories nobody granted, and a file written in place where nothing
  can be made beside it.
  These suites and `DynamicFilesTests` also pass on Linux (Swift 6.4.2,
  arm64, in Docker; as root there, so the write-in-place test doesn't meet
  a folder it can't write to).
  `RuntimeWasmTests` and `LinkedSliceTests` run `examples/ExampleDocuments`
  against `HostDocuments` and real files, as `App.wasm`, a sealed macOS
  slice and wasm2c output.
- `DynamicDefaultsTests`: the contract's keys and signatures, and the
  guest's `UserDefaults` and `@AppStorage` against a store in memory:
  what missing values read as, round trips of every type (a `Double`'s
  bits, `Int`'s limits), values of another kind, removal, a refused value,
  observation of a key and of the key list, enums by raw value, bindings,
  and a view that follows its settings.
- `RuntimeHostTests/HostDefaultsTests`: `FileDefaultsStorage` on a real
  file: values there after another launch, the file's exact bytes, no
  write for an unchanged value, the size limit, a damaged file moved
  aside, a failed write changing nothing (skipped as root, which a
  read-only directory doesn't stop); then the guest's `UserDefaults`
  through `NativeRuntime` across launches. `RuntimeWasmTests` launches
  `examples/ExampleDefaults` twice as `App.wasm` on one settings file, and
  `LinkedSliceTests` runs it as a sealed macOS slice and wasm2c output.
- `DynamicCoreModelTests`: the guest's `RuntimeModelStorage`,
  `FetchedResults` and `Query` through `NativeRuntime` to `HostModelStore`
  over CoreModel's in-memory backend. Every attribute type there and back,
  and nulls as nulls; about five hundred requests (comparisons of each
  type, string operators and options, relationships and key paths through
  them, arithmetic, compounds, sorts, limits and offsets) answered the
  same as the backend answers them itself; results read a record at a
  time, and unchanged by later writes; functions run in the guest; a
  batch applied in order, merging, and one that can't be applied changing
  nothing; requests and models the store refuses; observers told once per
  batch, in every storage of a store; a `Query` that follows writes,
  changes of its request and what its predicate reaches, and keeps its
  results when a fetch fails; a storage used before it's open; a store
  kept between openings, migrated, refused or emptied; no provider;
  the same code through `ModelStorage` on this and on CoreModel's own
  storage; the host's objects given what they can't hold; and every
  handle released at the end.
  `RuntimeWasmTests` runs `examples/ExampleModel` as `App.wasm` across two
  launches on one store, and `LinkedSliceTests` as a sealed macOS slice
  and wasm2c output on a store that has objects in it already.
- `RuntimeFormattingTests`: the formatting contracts over Swift Foundation,
  on macOS and Linux (Debian 13 in Docker): through the proxies as a guest
  calls them; locales and their separators, currencies and clocks; every
  number style, fraction digits and grouping, integers exact past 2^53;
  date styles, patterns, templates, parsing, time zones and relative
  dates; unknown styles and time zones replaced and logged; the user's locale from `LC_ALL`, `LANG` and `LANGUAGE` outside
  Apple platforms; formatters shared by configuration. Foundation differs
  between the two in three places, which `RuntimeFormatting` hides: Linux
  has no `RelativeDateTimeFormatter` (`Date.AnchoredRelativeFormatStyle`
  is used), its `NumberFormatter` loses integers past 2^53
  (`IntegerFormatStyle`), and it groups the POSIX locale's digits.
  And the system's clock, calendars, time zones and string comparison
  (`Documentation/Contracts/Formatting.md`), where the two agree in
  everything tested: a date's fields and back; the hour that doesn't
  exist and the one that happens twice, in Berlin and in Sydney; adding
  across a month's end, a leap day and a change of offset, with the
  fraction of a second kept; where a day, a week and a month start and
  end; ranges and ordinals; ISO 8601's weeks at a year's end; every
  calendar the contract names; the next match under each policy; names
  of months, weekdays and zones; a calendar and a zone that follow the
  user; orders with digits, case, width and accents in English, German
  and Swedish, stable and in one call; searching and folding; the
  midnight timer, the platform's notices and what the app missed in the
  background; and what the contracts don't know answering as no result.
- `DynamicFormattingTests`: the formatting contracts' names and
  signatures, and the guest's `SystemClock` against a scripted host: what
  changed told to the app's listener and to a stream, a view's reading
  noted and the view told once, and one delegate set for all of it.
- `RuntimeNetworkingTests`: the networking contracts over `URLSession`, on
  macOS and Linux (Debian 13 in Docker), against a `URLProtocol` that
  answers without a network: a round trip with headers, a body and the
  session's headers; chunks as they arrive; upload progress; redirects
  followed and refused; Basic challenges answered with a host-made
  credential, and those the guest can't answer; a refused response;
  cancelling before and after `resume`; an invalid URL; invalidation,
  which completes what's left and lets every delegate go; failures mapped
  to `NetworkError`; URL parsing, resolving and query decoding; and every
  configuration setting. Every guest callback is checked to arrive through
  `deliver` on the main queue. swift-corelibs-foundation's URLSession
  differs from Apple's in ways `RuntimeNetworking` hides or a test works
  around: it has no expensive or constrained networks and never waits for
  connectivity (those settings do nothing); it disregards a refused
  response and goes on loading (the task is cancelled and its data
  dropped); it sets a task's state after calling back (the task keeps the
  guest's view); it answers only Basic challenges with a credential and
  stops the process for others (other methods get the default handling);
  its TLS `NSURLError…` constants are one off Apple's (codes are matched
  as `URLError.Code`s); and the server trust and client certificate
  methods are unavailable. It also stops the process when a `URLProtocol`
  redirects, and retries an answered challenge over its own HTTP
  protocol, so on Linux the tests ask the session's delegate about
  redirects, challenges and progress directly; the end-to-end versions run
  on macOS.
- `DynamicSwiftUITests/InputTests`: a drag's values, phases and gesture
  state reset; a long press, `pressing` and a tap gesture; shortcuts on a
  button, on a view and taken away; `Commands` around the content, with a
  command tapped and its title following what it reads; detents, their
  selection both ways and their order. `RuntimeWasmTests` and
  `LinkedSliceTests` run `ExampleUI`'s card, menu, shortcuts and detents
  on the three engines.
- `DynamicWebKitTests`: the web contracts' keys and signatures; `WebPage`
  against a stand-in engine through `NativeRuntime`: the host page made on
  first use, state following the delegate, observation, the navigation
  decider, scripts answered out of order and awaited, and the host page
  destroyed with the guest's; the `WebView` node, and a `WebView(url:)`
  keeping one page across updates. A browser's and a mail reader's: the keys and
  signatures, `WebPage(configuration:)` nil where the host lacks a
  feature, every page made with its store and options, and each feature
  through the stand-in: the user agent and zoom, new pages, downloads,
  find, the security state, permissions, snapshots, removing data, a
  released page cancelling what waits, and the find bar's and gestures'
  props and event. `RuntimeWasmTests` and `LinkedSliceTests` run
  `examples/ExampleWeb` the same way, as `App.wasm`, a sealed macOS slice
  and wasm2c output, through its tabs, find, downloads, camera prompt,
  tab pictures, private tab and message page.
- `CRuntimeGLTests`: the GL shim against a recording GL and a block of
  "guest memory": pointers passed without copying, reads and writes at and
  past the end, sizes that would wrap, strings without a terminator, shader
  source arrays, image sizes by format, type and alignment, results whose
  size GL decides, the buffer rules for attributes and draws, a deleted
  buffer, a new context, and calls by index.
- `DynamicGraphicsTests`: the `Surface` contracts' keys and signatures, key
  codes, `SurfaceEvents`' pointer and key state, and a surface through
  `NativeRuntime`, every scalar type both ways.
- `Scripts/test_gles2.py`: the generated files are current, the table's
  shape, and the header against the iOS SDK's. `test_wasm2c_shim.py` also
  runs a hand-written module's GL calls against a fake GL in C (results,
  `glGetString`, a trap, a replaced context), and seals one.
- `RuntimeWasmTests` also covers the `env.gl` imports with a WAT guest, and
  runs `examples/ExampleGL` as `App.wasm` (built by `Scripts/build-wasm.sh
  ExampleGL`; skipped without it) against a recording GL: the first frame's
  shaders, buffer and draw, later frames, a touch, a key, and a lost
  context.
- `Scripts/test-gl-mesa.sh`: `ExampleGL` on a real GL, Mesa's software
  renderer in Docker with an EGL pbuffer. A C host
  (`Scripts/hosts/gl-mesa-host.c`) with just enough of `rt.h` starts the
  app and calls its surface delegate. Each run draws the triangle upright,
  upside down after π seconds, and again in a context made after the first
  was destroyed, and the frames of all three are byte-identical. It isn't
  part of `swift test`: it needs Docker and WABT.
  - The three runs: the Linux slice, `libapp.so`, loaded as a runner loads
    it, by a host built without the app (`-DHOST_LOADS -rdynamic`);
    `App.wasm` as a Linux slice (`wasm2c-shim.py slice`), loaded the same
    way; and `App.wasm` translated and compiled into the host against the
    image's libc.
  - The same host built without `-rdynamic` exports no `rt.h`, and the
    library must fail to load in it: `undefined symbol: rt_class`.
  - It passes on Ubuntu 24.04 for arm64, and under Docker's emulation
    for x86_64 and armv7 (`GL_MESA_PLATFORM`), which is the only run the
    x86_64 and armv7 native slices have had. On emulated armv7 Mesa's
    llvmpipe crashes while drawing, with no library loaded too, so that
    platform uses softpipe.
  - The native slice for arm64, with the same host built there, drew the
    same bytes under musl in Alpine 3.22 (finding 6), and the same bytes
    as the slice linked into the host as a `libapp.a`, when the slice
    still had one. The wasm2c slices haven't run under musl.
- `Scripts/test_guest_shared.py`: what `libapp.so`'s checks refuse, from
  `llvm-objdump` output written in the test, and from libraries linked
  from C for the three Linux architectures: a clean guest passes, and a
  constructor, thread-local storage, another export, another import and
  another manifest are each refused. The linked half is skipped without
  the toolchain.
- `LinkedSliceTests` runs `ExampleGL` too (`APPRUNTIME_LINKED_PRODUCT=
  ExampleGL`), as its sealed macOS slice and through wasm2c. The host's GL
  is `CFakeGL`, generated by `gles2.py`: every `gl*` function, writing
  down its arguments. Both engines produce the same 32 calls for the first
  frame, argument for argument.

## 6. Next

1. Settle the review items in §3 (allocator exports, guest error messages).
2. Players that interpret the render IR (§9.4): the iOS 13+ / macOS SwiftUI
   player, an adapter for AndroidSwiftUI's Compose interpreter, and
   Swift-iOS6's backend for iOS 6. More of the vocabulary (animations,
   gestures beyond taps, `GeometryReader`, images from the app's assets),
   and per-view re-evaluation. Pickers, sheets, alerts, confirmation
   dialogs, tab views, grids, forms, menus, toolbars, disclosure groups,
   links, swipe actions, search, shapes, date pickers, context menus and
   pull to refresh are in.
3. Manifest packager: `App.swift` → Info.plist / AndroidManifest, signing.
4. Hosts and backends (ObjC, JNI, Linux `rt-host`), in their own
   repositories or later here (Linux only).
   - The Linux host (LinuxAppRuntime) built an executable per app from
     the slice's `libapp.a`, which the slice no longer has. One runner
     that loads `libapp.so` is next there: it exports `rt.h`, checks the
     app at launch, and installs by copying the thinned bundle. Until
     then it can't take a bundle built from here.
5. `Surface` in the other hosts (`Documentation/Contracts/Graphics.md`):
   the GL context, the frame loop and input. The Darwin host has them
   (DarwinAppRuntime's `DarwinGraphics`).
6. The `GameController` contract, which is a draft
   (`Documentation/Contracts/`), and `Audio` in the hosts
   (`Documentation/Contracts/Audio.md`): `AVAudioEngine` in the Darwin
   host and SDL3 with GStreamer in the Linux one, then Android and the
   browser.
7. `WebContent` in the other hosts (`Documentation/Contracts/WebKit.md`):
   Android's `WebView`, and WPE on Linux (the Darwin host has `WKWebView`), where its child
   processes inside the launcher's sandbox are the open question. Then
   the browser features in every host ("What hosts still need" there):
   `features()`, the constructor with a store and options, new windows, downloads, find, permissions,
   snapshots, removing data and the node's new props. Then messages from
   a page's scripts to the app.
8. App data (§7.9) in the hosts. The model store needs a provider in
   the Linux host (`Documentation/Contracts/Persistence.md`):
   CoreModel-SQLite, with the stored model and the migration rules, as
   the Darwin host's `DarwinModelStore` has for `CoreDataModel`; then
   Android's and the browser's own host side, and the conformance vectors
   they'd check themselves with. In CoreModel: `@Entity` under Embedded
   Swift, a batch requirement on `ModelStorage`, `CoreDataModel` answering
   as the reference does, and the reference's own string bugs
   (`Persistence.md`, "Not checked yet"). And `Files` and `Defaults` in
   the other hosts: registering `HostFiles` and `HostDefaults` in the
   Linux host, and Android's and the browser's own. The Darwin host has
   them (DarwinAppRuntime's `DarwinFiles` and `DarwinDefaults`).
9. Pickers in the other hosts (`Documentation/Contracts/Documents.md`):
   the picker service and its descriptors in the Linux host; Android's and
   the browser's own host side. Each also turns the bundle's
   `RTDocumentTypes` into its own entries. The Darwin host has them
   (DarwinAppRuntime's `DarwinDocuments`), without iOS file coordination
   yet. Two things in the design are from the platforms' documentation and
   need a test: which export mode on iOS leaves the app with access, which
   the iOS Simulator confirmed and a device hasn't yet, and what Landlock
   does with a descriptor the picker service opened. Then sharing a file and opening
   one in another app, which the design leaves out.
10. Notifications in the other hosts (`Documentation/Contracts/Notifications.md`):
   the notification service in the Linux shell, which holds scheduled
   requests and each app's categories; Android's and the browser's own
   host side, where a push is built from the `rt.` keys. The Darwin host
   has them (DarwinAppRuntime's `DarwinNotifications`), tried on the iOS
   Simulator but not with APNs, and without the time-sensitive
   entitlement yet. None of the platform behaviour in the design has been
   checked on a device. Then an alarm that rings until answered, which
   the design leaves out and the planned Clocks app needs.
11. Background work in the other hosts (`Documentation/Contracts/BackgroundTasks.md`):
   the background service in the Linux host, and Android's own host side
   over `WorkManager`. Each needs a renderer that can be made before
   there's a window, and to start the app for a `.background` button and
   for a push when the manifest says `wakesApp`. The Darwin host has them
   (DarwinAppRuntime's `DarwinBackgroundTasks`), but no system has run a
   task or started its guest in the background yet: the iOS Simulator
   runs none, so it needs a device. `AppInfo` doesn't read
   `RTBackgroundTasks`, `RTCapabilityOptions` or `RTDocumentTypes` yet, so
   each host reads them itself.
12. Media in the other hosts (`Documentation/Contracts/MediaPlayer.md`,
   `NowPlaying.md`): a GStreamer engine and MPRIS in the Linux host, where
   the H.264 decoder is the distro's to ship; Android's and the browser's
   own host side. Each host's renderer shows a `VideoPlayer` node's
   engine. The Darwin host has them (DarwinAppRuntime's `DarwinMedia`),
   tried with MP3 and WAV on the iOS Simulator but not with video or on a
   device, and a muted player there still takes the sound from other
   apps. Then a
   queue for gapless albums, which both designs leave out.
13. Text in the other hosts (`Documentation/Contracts/TextEditor.md`): an
   engine over Cacao's text view in the Linux host, and Android's and the
   browser's own host side, which need an undo history of their own. Each
   host's renderer shows a `TextEditor` node's engine, honours `focused`,
   and reports `focus`. The Darwin host has them (DarwinAppRuntime's
   `DarwinText`), typed into on the iOS Simulator, where UIKit's undo
   wouldn't keep its history and the host keeps its own; input methods
   and large files are untested. Then styled text, for syntax colouring.
14. The clipboard in the other hosts (`Documentation/Contracts/Clipboard.md`):
   a `ClipboardPlatform` over the compositor's selection in the Linux
   host, and Android's and the browser's own host side. Each host's
   renderer makes `textSelection` text selectable. The Darwin host has
   them (DarwinAppRuntime's `DarwinClipboard`); the iOS Simulator couldn't
   show the paste alert, so what iOS does when the user allows a read
   needs a device. Then a
   `PasteButton` node, which is the only way past that alert.
15. Secrets and sign-in in the other hosts
   (`Documentation/Contracts/Secrets.md`): a `SecretStore` over the
   Secret Service in the Linux host, with the sandbox keeping guests off
   the session bus, and Android's and the browser's own host side. The
   system's browser with a scheme handler on Linux. Each host reads
   `RTAuthenticationSchemes`, which `AppInfo` doesn't yet. The Darwin
   host has both (DarwinAppRuntime's `DarwinSecrets` and
   `DarwinAuthentication`), and showed a provider's page on the iOS
   Simulator; nothing here has met a real provider.
16. Calendars in the hosts (`Documentation/Contracts/Calendars.md`): a
   `CalendarStore` over `EKEventStore` in the Darwin host, with its two
   levels of access and `EKEventStoreChanged`, and Android's own host
   side over `CalendarContract`. Linux needs a calendar service in the
   host that holds accounts and syncs them, which isn't decided: the
   core apps plan had the Calendar app sync for itself. How EventKit's
   and Android's expansion differ from `MemoryCalendarStore`'s hasn't
   been looked at. Then attendees, and the system's add-event sheet.
17. Contacts in the hosts (`Documentation/Contracts/Contacts.md`): a
   `ContactDirectory` over `CNContactStore` in the Darwin host, with
   `CNContactFormatter` for names, and Android's own host side over
   `ContactsContract`, where one person is several raw contacts. Linux
   needs a contacts service in the host, which isn't decided. How each
   platform's search differs from the one promise the contract makes
   hasn't been looked at. Then photos, once an `Image` can show one, and
   the system's contact picker.
18. The photo library in the hosts (`Documentation/Contracts/Photos.md`):
   a `PhotoStore` over PhotoKit in the Darwin host, with a requester for
   its two levels and a deleter, and one over `MediaStore` in the Android
   host; a `Photo` node in each renderer, drawn from the platform's
   thumbnails; and a photo picker, `DocumentPresenter.pickPhotos` over
   `PHPickerViewController` on iOS and `ACTION_PICK_IMAGES` on Android,
   whose host implements `Documents` itself. Linux needs a store over the
   user's Pictures and Videos folders. The packagers' entries for
   `.photoLibrary`. None of the per-host notes has been tried.
19. The camera in the hosts (`Documentation/Contracts/Camera.md`): a
   `CameraPlatform` and its engines over `AVCaptureSession` in the Darwin
   host, CameraX on Android and a GStreamer pipeline from the camera
   portal on Linux; a `CameraPreview` node in each renderer, with the tap
   and the pinch; the app's comings and goings told to
   `HostCameraCapture`; and the packagers' entries for `.microphone`. A
   capture is written at a path from `HostFiles`, which Android's picked
   documents aren't.
20. Dates for a guest (`Documentation/Contracts/Formatting.md`):
   swift-embedded-foundation's `PlatformHooks` trait, its header and a
   release; then the header's functions here, each a call to the host,
   so that `Date.now`, `Calendar`, `TimeZone` and `Locale` are real in a
   guest; the comparing methods on `String`; and `ExampleDates` on three
   engines. In the hosts: DarwinPackager's table of contracts needs the
   five new ones, a platform's own word of the zone and the clock
   changing where Foundation gives none, and
   `HostSystemClock.applicationWillEnterForeground()`. The Android host
   serves none of the formatting contracts.
21. Transfers in the hosts (`Documentation/Contracts/Transfers.md`): a
   `backgroundEngine` over a background `URLSession` in the Darwin host,
   matched to the records at launch; Android's own engines, OkHttp in
   front and a user-initiated data transfer job carried on; the transfer
   service in the Linux host. Each host gives `HostTransfers` a
   `storagePath` and a `notifier`, tells it of the app's comings and
   goings, and lists the contracts in its packager. Then starting the
   guest when a transfer ends, and a web page's downloads.
22. Environment values and split views in the hosts
   (`Documentation/Environment.md`): each renderer answers
   `environment()`, sends `environment` when the window changes, applies
   the `environment` and `preferredColorScheme` modifiers, and draws
   `NavSplit` and a list's selection: SwiftUI's own environment,
   `NavigationSplitView` and `List(selection:)` in the Darwin host;
   `Configuration` and `ListDetailPaneScaffold` on Android; libadwaita's
   settings and `AdwNavigationSplitView` on Linux. Then the size of a node,
   value-based navigation, and choosing several rows.
23. Maps in the hosts (`Documentation/Contracts/Maps.md`): each renderer
   draws a `Map` node with the platform's map, its content, controls and
   attribution, and reports `camera`, picks, taps and long presses;
   registers `HostMapsModule` with its service. SwiftUI's `Map` (iOS 17,
   macOS 14) or `MKMapView` in the Darwin host; MapLibre Native on
   Android, with a style URL chosen when the host is built; libshumate on
   Linux, over a tile source of the host's own. Then searching for places,
   directions and offline maps, which depend on the service.
24. Images in the hosts (`Documentation/Contracts/Drawing.md`): each host
   sets `HostImages.decoder` to the platform's (ImageIO in the Darwin
   host, `ImageDecoder` on Android, gdk-pixbuf on Linux, `createImageBitmap`
   in the browser), registers `HostDrawingModule`, and calls
   `HostImages.trim()` on a memory warning; each renderer draws an `Image`
   with `image` at the size it covers, applies `aspectRatio` and
   `clipped`, and zooms a `ScrollView` with `minZoom`, reporting `change`
   when a gesture ends. Then the rest of `Drawing`: the canvas, bitmaps and
   fonts.
25. Opening URLs and keeping the screen awake in the hosts
   (`Documentation/Contracts/Application.md`): `DarwinApplication`
   implements `openURL` and `setIdleTimerDisabled`; the Android and Linux
   hosts set `HostApplication.openURL` and `idleTimerDisabledChanged`;
   every renderer sends `tap` for a `Link` with `intercepts`.
26. Tags and tracks in the hosts (`Documentation/Contracts/MediaFiles.md`):
   each `MediaPlatform` reads tags (`AVURLAsset`, `MediaMetadataRetriever`,
   `GstDiscoverer`), and each `MediaEngine` lists its tracks and chooses
   them (`AVMediaSelectionGroup`, Media3's `Tracks`, `playbin`'s
   `current-audio` and `current-text`).
27. Canvases in the hosts (`Documentation/Contracts/Drawing.md`, "The
   canvas, built next"): each host supplies a `DrawingBackend` and a
   `DrawingRenderer` over the context it draws with (Silica's backends, or
   the platform's), and draws a `Canvas` node through `HostCanvas`. Then
   gradients, blend modes and text from a string in Silica, and
   `SilicaGL`.
28. Gestures, shortcuts, commands and detents in the hosts
   (`Documentation/Input.md`): each renderer recognizes `dragGesture` and
   `longPressGesture`, presses buttons for `keyboardShortcut`, puts a
   `Commands` node's menus in the platform's menu bar, and rests a sheet
   at its detents.
29. 32-bit PowerPC slices (`Documentation/PowerPC.md`): with swift-linux's
   toolchain installed, build `ExampleApp` for `linux-ppc7400` and run its
   self-check under `qemu-ppc` or on a G4; then the G3 slice, once
   swift-linux's library is built for the 750; and `LinuxAppRuntime`'s
   runner and renderer for PowerPC.
30. Fonts in the remaining hosts (`Documentation/Contracts/Fonts.md`):
   `DynamicFonts` and `RuntimeFonts` are built, with Core Text in
   DarwinAppRuntime's `DarwinFonts` and FreeType, HarfBuzz and Fontconfig
   in LinuxAppRuntime's `LinuxFonts`. Next: a `DynamicFonts` guest slice
   built with Embedded Swift, Android's engine over `Typeface`, `Paint`
   and `TextShaper` through swift-java, and the browser's. Sprites' labels
   need it first.
31. Sprites (`Documentation/Contracts/Sprites.md`), built: swift-sprite's
   own API in a guest, its engine running there and drawing on `Surface`.
   Upstream: `SpriteCore`, `SpritePhysics` and `SpriteGraph` building
   Embedded, for wasm32 among others, `Physics2D`, Box2D v3 ported to
   Swift and checked against the C library, and the classes
   `@export(interface)` so an Embedded app can make and subclass nodes
   (swift-sprite #73). Here: `Packages/Games` with `DynamicSprite`
   (`SpriteView`, `SpriteInput`, the GLES 2 backend, `SpriteAssets`,
   `BitmapFont.typeface`, `HostSceneAudio` over `Audio`'s `AudioEngine`,
   with pan),
   `sprite-bake`, which `guest.py bundle` runs on a `Sprites` folder,
   and `Examples/ExampleSprites`, run under WasmKit
   (`ExampleSpritesWasmTests`), in `LinkedSlice` and on Mesa
   (`test-gl-mesa.sh --product ExampleSprites`). `Physics2D`'s
   benchmark is measured (§4, "Physics2D benchmark"). BMFont files
   are baked with the sprites (`.spritefont`), and the example's
   "PAUSED" is in one. SpriteKit `.sks` files are baked too: swift-sprite's
   `SpriteScene` holds what `SpriteFormats` reads of them and builds
   Embedded, with a binary form (swift-sprite #76, #77, #78), so
   `SpriteAssets.scene(named:)` builds their nodes in the guest; the
   example's sparks are `sparks.sks`. The example plays on two hosts:
   DarwinAppRuntime on macOS, where it draws, a drag and the arrow keys
   move the ship, and it played for minutes, after an audio fix there and
   finding 13 here; and LinuxAppRuntime, headless on Mesa, for five
   minutes, with no host changes. Not yet: the iOS Simulator, Android,
   the browser, and listening to its sound.
32. Scenes (`Documentation/Contracts/Scenes.md`), approved as a design:
   swift-scene's `SceneGraph` in a guest, the same way. Upstream:
   `SceneCore` and `SceneGraph` building Embedded, the renderer moved to
   `SceneGL` with GLSL ES 1.00, `SceneArchive` and `scene-convert
   --baked` for the baked form, read with PureSwift's
   swift-binary-parsing (which swift-scene moves to, and which builds
   Embedded under the Swift SDK); `Physics3D` after `Physics2D`. Then
   `DynamicScene` (`SceneView`, rays and hits, the orbit camera, the GLES 2
   backend) and `examples/ExampleScene`.
   - **Done upstream:** `SceneCore`, `SceneGraph` and `ScenePhysics`
     build Embedded (swift-scene #80), for Linux, x86_64 bare metal and
     wasm32, checked by `Tools/build-embedded.sh` in CI. Their
     elementary functions come from swift-math's `SwiftMath` in Embedded
     builds, which swift-sprite moved to as well (swift-sprite #79);
     `Node.parent` is a `NodeLink` there, as in `SpriteGraph`.
     `ScenePhysics` is empty in a guest until `Physics3D`.
   - **swift-binary-parsing:** `BinaryParsing` itself already builds
     with the Embedded wasm SDK, in debug and release; PureSwift's fork
     #1 adds the CI job.
   - **Done upstream, after:** `Node.addChildren` with the builder and a
     public `OrbitCamera` in `SceneGraph` (swift-scene #83). The renderer
     moved out of `SceneSDL` into `SceneGL`, which takes a GL procedure
     loader (#85), and draws on OpenGL ES 2.0 (#87): `GLDialect`, GLSL ES
     1.00 through a compatibility header, attributes set at each draw,
     16-bit indices where OES_element_index_uint is missing, and no
     post-processing, reflections, backgrounds, shader modifiers or MSAA
     there. Its tests compare ES 2.0 frames with OpenGL 3.3's under Mesa
     in Linux CI. `SceneArchive` and `scene-convert --baked` write and
     read the baked form, Embedded, with BinaryParsing (#88); textures go
     beside it in `<name>_textures/`. Then `Physics3D`, Box3D ported to
     Swift in six phases (swift-scene #94 to #103), with `ScenePhysics`
     over it, so it builds Embedded.
   - **Built:** `DynamicScene` (#60), then the bake step and the example
     (#61): `guest.py bundle` runs `scene-convert --baked --strict` on
     each model in `resources/Scenes`, and `Examples/ExampleScene`, a
     textured ship turning over a floor ringed by crates that pulse on a
     tap, runs on the host, under WasmKit, as a sealed macOS slice and
     through wasm2c, and on Mesa. It needed swift-scene #90 and
     PureSwift/swift-binary-parsing#2 (§4, findings 14 and 15). Then
     physics (#62): `DynamicScene` re-exports `ScenePhysics`, and the
     example's crates are bodies on the floor that a tap throws up, in
     every one of those tests. App.wasm grew from 1.32 to 2.10 MB.
33. Queries that answer later: `NFCReader.availability(_:)` and
   `LocationManager.isLocationServicesEnabled(_:)` answer through
   `NFCAvailabilityCallback` and `LocationServicesCallback` instead of
   returning, and `AsyncNFCReader.availability` and
   `AsyncLocationManager.isLocationServicesEnabled` are `async`. Linux
   asked neard and GeoClue over D-Bus for them and blocked the main thread
   up to 2 s; Core Location's `locationServicesEnabled()` mustn't be asked
   on the main thread either. `authorizationStatus()` and
   `setProximityMonitoringEnabled(_:)` keep their signatures and never
   wait: a host answers `notDetermined`, or reports proximity monitoring
   on, until its service has answered. Both hosts have moved to them
   (DarwinAppRuntime #26, LinuxAppRuntime #23): LinuxDBus no longer has
   `callAndWait`, and LinuxLocation talks to GeoClue through
   PureSwift/DBus's generated GeoClue2 client.
