// The example 3D scene's manifest (§7.1). Build its bundle, with the ship
// baked, with:
//
//     Scripts/guest.py bundle --package Packages/Games \
//         --manifest Packages/Games/Examples/ExampleScene/App.swift
import AppManifest

let app = App(
    id: "org.pureswift.example.scene",
    name: "Scene",
    version: "1.0", build: 1,
    product: "ExampleScene",
    capabilities: [
        // The Surface contract requires it.
        .graphics(.gles2),
    ],
    platforms: [.iOS("18.0"), .macOS("15.0"), .linux]
)
