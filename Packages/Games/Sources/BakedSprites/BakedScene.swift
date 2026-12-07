//
//  BakedScene.swift
//  BakedSprites
//

/// The files a SpriteKit `.sks` bakes to, which swift-sprite's `SpriteScene`
/// writes and reads: a scene or node archive, the tile sets of a tile-set
/// archive, or an action library.
public enum BakedScene {

    /// A scene, or a node of any kind at the root: `name.spritescene`.
    public static let sceneExtension = "spritescene"

    /// A tile-set archive's sets: `name.spritetileset`.
    public static let tileSetExtension = "spritetileset"

    /// An action library: `name.spriteactions`.
    public static let actionsExtension = "spriteactions"

    /// The name of the scene an `SKReferenceNode` names, as the baker and
    /// the app look it up: `Levels/Boss.sks` and `Boss` are both `Boss`.
    public static func sceneName(forReference reference: String) -> String {
        var name = Substring(reference)
        if let slash = name.lastIndex(of: "/") { name = name[name.index(after: slash)...] }
        if name.hasSuffix(".sks"), name.count > 4 { name = name.dropLast(4) }
        return String(name)
    }

    /// The name of an image a scene names, as the app looks it up:
    /// `../Art/rock.png` and `rock@2x.png` are both `rock`, and the folder
    /// of an image inside an `.atlas` folder is its atlas.
    public static func imageName(_ path: String) -> (atlas: String?, image: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        var image = parts.last.map(String.init) ?? path
        for suffix in [".png", ".PNG", ".jpg", ".jpeg"] where image.hasSuffix(suffix) && image.count > suffix.count {
            image = String(image.dropLast(suffix.count))
            break
        }
        for scale in ["@2x", "@3x", "@1x"] where image.hasSuffix(scale) && image.count > scale.count {
            image = String(image.dropLast(scale.count))
            break
        }
        var atlas: String?
        if parts.count > 1 {
            let folder = parts[parts.count - 2]
            for suffix in [".atlasc", ".atlas"] where folder.hasSuffix(suffix) && folder.count > suffix.count {
                atlas = String(folder.dropLast(suffix.count))
                break
            }
        }
        return (atlas, image)
    }
}
