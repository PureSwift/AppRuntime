// The example sprite game's manifest (§7.1). Build its bundle, with the
// sprites baked, with:
//
//     Scripts/guest.py bundle --package Packages/Games \
//         --manifest Packages/Games/Examples/ExampleSprites/App.swift
import AppManifest

let app = App(
    id: "org.pureswift.example.sprites",
    name: "Sprites",
    version: "1.0", build: 1,
    product: "ExampleSprites",
    capabilities: [
        // The Surface contract requires it.
        .graphics(.gles2),
        // HostSceneAudio plays the hit sound through the Audio contract.
        .audio,
    ],
    platforms: [.iOS("18.0"), .macOS("15.0"), .linux]
)
