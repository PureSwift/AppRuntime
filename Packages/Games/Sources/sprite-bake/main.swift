//
//  main.swift
//  sprite-bake
//
//  sprite-bake <Sprites folder> <output folder>
//
//  Bakes an app's sprites for a guest (SpriteBaker); `Scripts/guest.py
//  bundle` runs it when an app's resources have a `Sprites` folder.
//

import Foundation
import SpriteBaking

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: sprite-bake <Sprites folder> <output folder>\n".utf8))
    exit(2)
}
do {
    try await SpriteBaker.bake(from: URL(filePath: arguments[1]), to: URL(filePath: arguments[2]))
} catch {
    FileHandle.standardError.write(Data("sprite-bake: \(error)\n".utf8))
    exit(1)
}
