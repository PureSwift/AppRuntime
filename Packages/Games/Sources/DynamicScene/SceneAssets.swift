//
//  SceneAssets.swift
//  DynamicScene
//

#if !EMBEDDED_NO_CONCURRENCY
import _Concurrency
#endif
import DynamicFiles
import GamePNG
import SceneArchive
import SceneCore
import SceneGraph

/// The app's baked scenes, and the textures beside them.
///
/// `Scripts/guest.py bundle` bakes each model in the app's
/// `resources/Scenes` folder with `scene-convert --baked`: `ship.glb`
/// becomes `ship.scene`, with its textures in `ship_textures/`. A guest
/// reads files only asynchronously, so the app loads them once, before its
/// first scene, and then makes scenes from them as it likes:
///
/// ```swift
/// try await SceneAssets.load()
///
/// let scene = try Scene.named("ship")
/// ```
///
/// Each ``scene(named:)`` reads the archive again, so two scenes of one
/// name share nothing. Textures are decoded the first time they're drawn,
/// and kept: a scene's materials name them by their path beside the
/// archive, `ship_textures/image0.png`.
///
/// - PNG textures decode in the guest, with `GamePNG`. Others, such as
///   JPEG, draw untextured.
public final class SceneAssets {

    /// The scenes `load()` reads, and `Scene.named` looks in.
    public static let shared = SceneAssets()

    /// Why the scenes didn't load.
    public enum Error: Swift.Error, Equatable, Sendable {

        /// A file or folder couldn't be read.
        case file(String, FileError)
    }

    /// The baked scenes, by name without `.scene`.
    private var archives: [String: [UInt8]] = [:]

    /// Everything else, by path from the folder: the textures.
    private var files: [String: [UInt8]] = [:]

    /// Textures decoded so far, by path; nil for one that didn't decode.
    private var images: [String: ImageBuffer?] = [:]

    public init() { }

    /// The names of the scenes added, sorted.
    public var sceneNames: [String] {
        archives.keys.sorted()
    }

    // MARK: Loading

    /// The baked scenes in the app's bundle.
    public static let bundleDirectory = FilePath(.bundle, "Scenes")

    #if !EMBEDDED_NO_CONCURRENCY
    /// Loads the app's scenes into ``shared``.
    public static func load(from directory: FilePath = bundleDirectory) async throws(Error) {
        try await shared.load(from: directory)
    }

    /// Reads every file in `directory` and the folders in it, and adds them.
    public func load(from directory: FilePath) async throws(Error) {
        var found: [String: [UInt8]] = [:]
        var folders = [""]
        while let folder = folders.popLast() {
            let path = folder.isEmpty ? directory : directory / String(folder.dropLast())
            let names: [String]
            do {
                names = try await FileManager.default.contentsOfDirectory(at: path)
            } catch {
                throw .file(path.path, error)
            }
            for name in names {
                if name.hasSuffix("/") {
                    folders.append(folder + name)
                    continue
                }
                do {
                    found[folder + name] = try await FileManager.default.contents(at: path / name)
                } catch {
                    throw .file(folder + name, error)
                }
            }
        }
        add(found)
    }
    #endif

    /// Reads every file in `directory` and the folders in it, and adds them,
    /// then calls `completion`, for builds without concurrency.
    public func load(from directory: FilePath = bundleDirectory,
                     completion: @escaping (Result<Void, Error>) -> Void) {
        read(folders: [""], files: [], in: directory, into: [:], completion: completion)
    }

    /// Lists the folders still to list, then reads the files found.
    private func read(folders: [String], files paths: [String], in directory: FilePath,
                      into found: [String: [UInt8]], completion: @escaping (Result<Void, Error>) -> Void) {
        if let folder = folders.last {
            let path = folder.isEmpty ? directory : directory / String(folder.dropLast())
            FileManager.default.contentsOfDirectory(at: path) { result in
                switch result {
                case let .failure(error):
                    completion(.failure(.file(path.path, error)))
                case let .success(names):
                    var folders = Array(folders.dropLast()), paths = paths
                    for name in names {
                        if name.hasSuffix("/") {
                            folders.append(folder + name)
                        } else {
                            paths.append(folder + name)
                        }
                    }
                    self.read(folders: folders, files: paths, in: directory, into: found, completion: completion)
                }
            }
            return
        }
        guard let next = paths.last else {
            add(found)
            completion(.success(()))
            return
        }
        FileManager.default.contents(at: directory / next) { result in
            switch result {
            case let .failure(error):
                completion(.failure(.file(next, error)))
            case let .success(bytes):
                var found = found
                found[next] = bytes
                self.read(folders: [], files: Array(paths.dropLast()), in: directory, into: found, completion: completion)
            }
        }
    }

    /// Adds files by their path from the scenes folder: `name.scene`
    /// archives, and the textures beside them. A file of a path already
    /// added replaces it.
    ///
    /// Archives are checked when a scene is made of them, by
    /// ``scene(named:)``.
    public func add(_ files: [String: [UInt8]]) {
        for (path, bytes) in files {
            if path.hasSuffix(".scene"), !path.contains("/") {
                archives[String(path.dropLast(".scene".count))] = bytes
            } else {
                self.files[path] = bytes
                images[path] = nil
            }
        }
    }

    // MARK: Scenes

    /// A new scene from the archive of that name.
    public func scene(named name: String) throws(SceneLoadError) -> Scene {
        guard let bytes = archives[name] else {
            throw .notFound(name)
        }
        do throws(SceneArchiveError) {
            return try Scene(archive: bytes)
        } catch {
            if case let .version(version) = error {
                throw .version(name, version)
            }
            throw .damaged(name, error)
        }
    }

    // MARK: Textures

    /// The texture at a path from the scenes folder, decoded the first time
    /// it's asked for; nil if there's none, or it isn't a PNG that decodes.
    public func image(atPath path: String) -> ImageBuffer? {
        if let decoded = images[path] {
            return decoded
        }
        guard let bytes = files[path] else {
            return nil
        }
        var image: ImageBuffer?
        do throws(PNGFile.Error) {
            let png = try PNGFile.decode(bytes)
            image = ImageBuffer(width: png.width, height: png.height, format: .rgba8, pixels: png.pixels)
        } catch {
            print("SceneAssets: \(path) isn't a PNG that decodes.")
        }
        images[path] = .some(image)
        return image
    }

    /// Reads `.path` textures, and `.named` ones as a path with or without
    /// `.png`, from these assets.
    public var textureLoader: (TextureSource) -> ImageBuffer? {
        { [self] source in
            switch source {
            case let .path(path):
                image(atPath: path)
            case let .named(name):
                image(atPath: name) ?? image(atPath: name + ".png")
            case .image:
                nil
            }
        }
    }
}

/// A guest runs on one thread, and a host build's app reads its assets on
/// the main thread, as it reads files.
extension SceneAssets: @unchecked Sendable {}

/// Why a scene couldn't be made.
public enum SceneLoadError: Error, Equatable, Sendable {

    /// No baked scene has the name: there's no `name.scene` in the scenes
    /// folder, or the assets aren't loaded.
    case notFound(String)

    /// The scene was baked in another format version. The bundle is built
    /// with the app, so this means it was built with another swift-scene.
    case version(String, UInt32)

    /// The archive is damaged.
    case damaged(String, SceneArchiveError)
}

public extension Scene {

    /// A new scene from the baked scene of that name, in
    /// ``SceneAssets/shared``.
    ///
    /// ```swift
    /// let scene = try Scene.named("ship")    // ship.scene, baked from ship.glb
    /// ```
    static func named(_ name: String) throws(SceneLoadError) -> Scene {
        try SceneAssets.shared.scene(named: name)
    }
}
