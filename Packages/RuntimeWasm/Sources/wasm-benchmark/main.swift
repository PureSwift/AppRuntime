// Times swift-sprite's Physics2D benchmark module under WasmKit, as
// swift-sprite's physics2d-benchmark times Physics2D natively: each scene as
// Box2D's benchmark app runs it with one worker, steps 1..<n timed, and the
// checksum the world ends in, which must equal the native one.
//
//   swift run -c release wasm-benchmark <Physics2DBenchmark.wasm> [--scene name] [--repeats 1] [--steps n]
//
// swift-sprite's Scripts/build-benchmark-wasm.sh builds the module.

import Foundation
import WasmKit
import WasmKitWASI

struct Options {
    var path: String?
    var scene: String?
    var repeats = 1
    var steps: Int32?
}

func usage() -> Never {
    print("usage: wasm-benchmark <Physics2DBenchmark.wasm> [--scene name] [--repeats n] [--steps n]")
    exit(2)
}

var options = Options()
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    if !argument.hasPrefix("--") {
        guard options.path == nil else { usage() }
        options.path = argument
        continue
    }
    guard let value = arguments.popFirst() else { usage() }
    switch argument {
    case "--scene": options.scene = value
    case "--repeats": options.repeats = max(1, Int(value) ?? 0)
    case "--steps": options.steps = max(1, Int32(value) ?? 0)
    default: usage()
    }
}
guard let path = options.path else { usage() }

/// The module, instantiated, and its exports.
final class Benchmark {
    let wasi: WASIBridgeToHost
    let instance: Instance
    let memory: Memory

    init(bytes: [UInt8]) throws {
        let module = try parseWasm(bytes: bytes)
        let store = Store(engine: Engine())
        var imports = Imports()
        wasi = try WASIBridgeToHost(args: [], environment: [:], preopens: [WASIBridgeToHost.Preopen]())
        wasi.link(to: &imports, store: store)
        instance = try module.instantiate(store: store, imports: imports)
        guard let memory = instance.exports[memory: "memory"] else { throw Failure("no memory export") }
        self.memory = memory
        _ = try function("_initialize")()
    }

    deinit {
        try? wasi.close()
    }

    func function(_ name: String) throws -> Function {
        guard let function = instance.exports[function: name] else { throw Failure("no \(name) export") }
        return function
    }

    func i32(_ name: String, _ arguments: Int32...) throws -> Int32 {
        let results = try function(name)(arguments.map { .i32(UInt32(bitPattern: $0)) })
        guard case .i32(let value)? = results.first else { throw Failure("\(name) returned no i32") }
        return Int32(bitPattern: value)
    }

    func name(_ scene: Int32) throws -> String {
        let pointer = try i32("bench_name", scene)
        guard pointer != 0 else { throw Failure("no scene \(scene)") }
        return try memory.withUnsafeBufferPointer(offset: UInt(pointer), count: memory.byteCount - Int(pointer)) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// One run: the milliseconds steps 1..<stepCount took, and the checksum.
    func run(_ scene: Int32, _ stepCount: Int32) throws -> (Double, UInt64) {
        guard try i32("bench_setup", scene) == 0 else { throw Failure("bench_setup(\(scene)) failed") }
        let step = try function("bench_step")
        _ = try step([.i32(0)])
        let clock = ContinuousClock()
        let start = clock.now
        for index in 1 ..< stepCount {
            _ = try step([.i32(UInt32(index))])
        }
        let elapsed = clock.now - start
        guard case .i64(let checksum)? = try function("bench_checksum")().first else {
            throw Failure("bench_checksum returned no i64")
        }
        _ = try function("bench_teardown")()
        let (seconds, attoseconds) = elapsed.components
        return (Double(seconds) * 1000 + Double(attoseconds) / 1e15, checksum)
    }
}

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

do {
    let bytes = Array(try Data(contentsOf: URL(fileURLWithPath: path)))
    #if DEBUG
    let build = "debug"
    #else
    let build = "release"
    #endif
    print("engine: WasmKit, \(build) build, minimum of \(options.repeats) runs")
    print()
    print(pad("scene", 16) + pad("steps", 8) + pad("ms", 14) + "checksum")
    var found = false
    var deterministic = true
    let count = try Benchmark(bytes: bytes).i32("bench_count")
    for scene in 0 ..< count {
        let catalog = try Benchmark(bytes: bytes)
        let name = try catalog.name(scene)
        guard options.scene == nil || options.scene == name else { continue }
        found = true
        let stepCount = try options.steps ?? catalog.i32("bench_steps", scene)
        var best = Double.infinity
        var checksums: Set<UInt64> = []
        for _ in 0 ..< options.repeats {
            // A fresh instance each run, as a fresh process is natively.
            let (ms, checksum) = try Benchmark(bytes: bytes).run(scene, stepCount)
            best = min(best, ms)
            checksums.insert(checksum)
        }
        if checksums.count > 1 { deterministic = false }
        let hex = checksums.map { String($0, radix: 16) }.map { String(repeating: "0", count: 16 - $0.count) + $0 }
        print(pad(name, 16) + pad("\(stepCount)", 8) + pad(String(format: "%.1f", best), 14)
              + hex.sorted().joined(separator: " "))
    }
    if !found {
        print("no scene named \(options.scene ?? "")")
        exit(2)
    }
    exit(deterministic ? 0 : 1)
} catch {
    print("error: \(error)")
    exit(1)
}
