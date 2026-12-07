#!/usr/bin/env swift
//
//  make-example-sparks.swift
//
//  Writes ExampleSprites' spark burst as a SpriteKit scene file, as Xcode's
//  particle editor would: an SKEmitterNode at the root, drawing the game
//  atlas's spark. The file is committed; run this, on macOS, only to change it.
//
//      Scripts/make-example-sparks.swift
//

import Foundation
import SpriteKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let output = root.appending(path: "Packages/Games/Examples/ExampleSprites/resources/Sprites/sparks.sks")

let emitter = SKEmitterNode()
emitter.name = "sparks"
// Named, not loaded: sprite-bake finds "spark" among the folder's atlases.
emitter.particleTexture = SKTexture(imageNamed: "spark")
emitter.particleBirthRate = 600
emitter.numParticlesToEmit = 24
emitter.particleLifetime = 0.5
emitter.particleSpeed = 140
emitter.particleSpeedRange = 60
emitter.emissionAngleRange = 2 * .pi
emitter.particleAlphaSpeed = -2
emitter.particleColorBlendFactor = 0
emitter.zPosition = 5

let data = try NSKeyedArchiver.archivedData(withRootObject: emitter, requiringSecureCoding: false)
try data.write(to: output)
print("Wrote \(output.path)")
