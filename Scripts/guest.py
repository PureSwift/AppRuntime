#!/usr/bin/env python3
"""
Builds guest code: compiles a Swift package's guest library product for each
target, seals the native slices, links App.wasm, and assembles the universal
bundle that is handed to a host (Documentation/DynamicRuntime.md §5.1, §7.5).

No host code is built. The host picks a slice, links or loads it, and checks
SDK compatibility. A Linux slice is libapp.so, which a runner loads as it
is: installing it takes no compiler or linker (§7.6). Every other native
slice is libapp.a, which its host links.

    guest.py targets
    guest.py slice  --product ExampleApp --target linux-arm64 [--manifest App.swift] [--package PATH]
    guest.py bundle --manifest App.swift [--target ID ...] [--output DIR]
    guest.py bundle --product ExampleApp --id org.example.app --name Example
                    --version 1.0 --build 1 [--target ID ...] [--capability bluetooth ...]
                    [--resources DIR] [--icon FILE] [--output DIR]

With --manifest, App.swift (DynamicRuntime.md §7.1) supplies the product,
identity, capabilities, platforms and icon; it's compiled with the
AppManifest library and run sandboxed (manifest.py). Its checks must pass,
its JSON goes into every slice's rt.manifest section, and the other flags
override it. Without --target, the bundle has the manifest's platforms.

Slices are written to <package>/.build/guest/<product>/<target>/ and bundles
to <package>/.build/guest/<product>/<id>.app unless --output is given.

Offline, as a system image's build is: --dependency [identity=]path, once
for each package the product uses, reads the graph from those checkouts'
manifests instead of resolving it with SwiftPM, and --plugin-path names the
directory of the macro plugins already built as libraries (AppRuntime's
CMake builds them, APPRUNTIME_BUILD_MACROS), which aren't built then. A
target whose toolchain or SDK isn't installed is skipped unless it's named,
App.wasm among them.

Requirements: the Swift toolchain selected for the package (.swift-version),
the matching Embedded wasm Swift SDK for wasm32, and Xcode command line tools
for the Apple targets. For concurrency in the linux-arm64 and
android-arm64-v8a slices, the Embedded modules and runtime for
aarch64-unknown-linux-gnu: arm64 Linux toolchains include them, and
Scripts/fetch-embedded-linux.sh copies them from the swift Docker image. For
concurrency in the linux-x86_64 and android-x86_64 slices, those for
x86_64-unknown-none-elf (macOS toolchains) or x86_64-unknown-linux-gnu
(x86_64 Linux toolchains).

Limitations: target settings from Package.swift (defines, unsafe flags,
platform-conditional dependencies) are not read, apart from dependencies
gated on a trait that isn't enabled by default, which are left out, and
experimental features a target enables unconditionally, which are passed
on; every target is compiled as an Embedded Swift library with the
settings below.
"""

import argparse
import hashlib
import json
import os
import plistlib
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path

import gles2
import manifest as app_manifest

ABI_VERSION = 1

# Symbols a sealed native slice may leave undefined (§7.5).
ALLOWED_UNDEFINED = re.compile(
    r"^(rt_[a-z0-9_]+|gl[A-Z][A-Za-z0-9]*|malloc|free|posix_memalign|memcpy|memmove|memset|memcmp"
    r"|abort|write|clock_gettime|arc4random_buf|getentropy|putchar)$"
)
# ARM EABI spellings of memcpy/memset; glibc, musl and bionic export them.
ALLOWED_ARM_EABI = re.compile(r"^__aeabi_mem(cpy|move|set|clr)[48]?$")
# Apple targets link against libSystem, which also provides bzero, libm and
# the stack protector (the x86_64 concurrency runtime is built with it), and
# re-exports compiler-rt (soft-float and 64-bit integer helpers that the
# soft-float armv7-apple-none-macho target calls, as Swift-iOS6 does).
ALLOWED_APPLE = re.compile(
    r"^(bzero|__bzero|ceil|floor|trunc|round|roundf|sqrt|fmod|fma|fmaf|__stack_chk_fail|__stack_chk_guard"
    r"|__(ashl|ashr|lshr|mul|div|udiv|mod|umod|neg|add|sub|eq|ne|lt|le|gt|ge|unord|cmp|ucmp"
    r"|fix|fixuns|float|floatun|extend|trunc|pow)[a-z]*[0-9]?)$"
)
GUEST_EXPORTS = ("rt_main", "rt_dispatch", "rt_finalize")
# OpenGL ES 2.0 under WebGL 1 rules (§8.1): the same functions in every
# mode, as `env.gl` imports on wasm32 and the platform's symbols natively.
GL_FUNCTIONS = {function.name for function in gles2.functions()}
GL_IMPORTS = gles2.imports()
SUPPORT = Path(__file__).resolve().parent / "support"
GLIBC_ONLY = re.compile(r"(_chk$|^__errno_location$|^__errno$|^__tls_get_addr$|@)")

# ---------------------------------------------------------------------------
# Targets
# ---------------------------------------------------------------------------

ARMV7_HARD = ["-mfloat-abi=hard", "-mfpu=vfpv3-d16"]      # Linux armhf: AAPCS-VFP
ARMV7_SOFTFP = ["-mfloat-abi=softfp", "-mfpu=vfpv3-d16"]  # Android armeabi-v7a

# kind: wasm | elf | macho. A target with several "slices" is a fat archive.
#
# Apple: the toolchain's Embedded stdlib for OS triples requires iOS 18 /
# macOS 14, and there is none for tvOS, watchOS or visionOS. Embedded code
# makes no OS calls, so arm64 slices are compiled for arm64-apple-none-macho
# (the same Darwin calling convention) and stamped with the platform and
# minimum OS when sealed. x86_64 has no none-macho stdlib; it is compiled for
# macOS 26, which folds away #available checks (their runtime helper isn't in
# the allowed symbols), and stamped 10.15. arm64_32 (watchOS 6 hardware) has no Embedded
# stdlib at all, so those watches use App.wasm.
APPLE_ARM64 = "arm64-apple-none-macho"
# x18 is Apple's platform register: the kernel may zero it whenever the
# thread is switched out. The bare-metal triple uses it like any other, so a
# slice's code read a pointer it had kept there as null, now and then
# (Implementation.md, finding 13); -ffixed-x18 reserves it, as Apple's OS
# triples do.
APPLE_ARM64_FLAGS = ["-ffixed-x18"]

# Slices link the Embedded concurrency runtime, with DynamicRuntime's guest
# executor (§5.4) supplying its executor hooks. Native slices also seal in
# support/concurrency.c, for the few libc calls the runtime makes outside the
# §7.5 set. The toolchain has no runtime (or _Concurrency module) for
# aarch64-none-none-elf, so the arm64 ELF slices are compiled for
# aarch64-unknown-linux-gnu when its Embedded modules and runtime are
# available (same AAPCS64 code; os(Linux) is true there), and without
# concurrency otherwise. x86_64 Linux toolchains likewise have them only for
# x86_64-unknown-linux-gnu, not x86_64-unknown-none-elf, so the x86_64 ELF
# slices fall back to that triple there (the same System V code). canImport(_Concurrency) can't detect that, so
# packages check this define.
NO_CONCURRENCY = ["EMBEDDED_NO_CONCURRENCY"]
# Modules that take the names of Apple frameworks in guest builds, so guest
# code says `import SwiftUI`, `import Observation` and `import WebKit`
# (§5.3, §9).
# The package can't name them that: on Apple hosts, Foundation would find
# them instead of the SDK's.
GUEST_MODULE_NAMES = {"DynamicObservation": "Observation", "DynamicSwiftUI": "SwiftUI", "DynamicWebKit": "WebKit",
                      "DynamicMapKit": "MapKit"}
CONCURRENCY_SUPPORT = "concurrency.c"
# For a Linux triple, the Clang importer looks for glibc headers to map, and
# warns without a sysroot. Guest code never includes libc headers.
LIBC_WARNINGS = ("libc not found for 'aarch64-unknown-linux-gnu'", "libc not found for 'x86_64-unknown-linux-gnu'",
                 "libc not found for 'powerpc-unknown-linux-gnu'")
# The concurrency triples for ELF slices whose bare-metal triple has no
# Embedded concurrency runtime. Their runtimes were built for a hosted
# Linux: linux-gnu.c supplies libstdc++'s tree, glibc's errno and stderr,
# and the stack protector, and aarch64-linux.c outline atomics.
AARCH64_LINUX = dict(triple="aarch64-unknown-linux-gnu", cflags=["-mno-outline-atomics"],
                     support=["aarch64-linux.c", "linux-gnu.c"])
X86_64_LINUX = dict(triple="x86_64-unknown-linux-gnu", support=["linux-gnu.c"])
PPC32_LINUX = dict(triple="powerpc-unknown-linux-gnu", support=["linux-gnu.c"])
# 32-bit PowerPC: big-endian, hard-float, the SVR4 ABI, built with
# swift-linux's toolchain, which has the Embedded Swift standard library for
# it that the default toolchain lacks (Documentation/PowerPC.md). Target IDs
# take Mach-O's CPU names: ppc7400 (G4), ppc750 (G3).
SWIFT_LINUX = "swift-linux"
SWIFT_LINUX_ENVIRONMENT = "RT_SWIFT_LINUX_TOOLCHAIN"
TARGETS = {
    "wasm32": dict(kind="wasm", triple="wasm32-unknown-wasip1",
                   about="WASI reactor module, every host"),
    # Swift-iOS6 (https://github.com/colemancda/Swift-iOS6): ARM, not Thumb,
    # because dyld enters a Thumb entry point in ARM state; r9 reserved,
    # because the bare-metal target keeps values in it across calls into
    # libSystem. The host still realigns the stack on calls into the slice
    # (iOS keeps it 4-byte aligned, AAPCS expects 8) and fixes Thumb bits
    # in the prebuilt concurrency runtime after its final link.
    "ios-armv7": dict(kind="macho", about="iOS 6, Embedded Swift armv7 (Swift-iOS6 setup)", maximum="10.3", slices=[
        dict(triple="armv7-apple-none-macho", arch="armv7", platform="ios", minimum="6.0",
             cflags=["-marm", "-ffixed-r9"], support=["ios6-compat.c"])]),
    "ios-arm64": dict(kind="macho", about="iOS 13", slices=[
        dict(triple=APPLE_ARM64, arch="arm64", cflags=APPLE_ARM64_FLAGS, platform="ios", minimum="13.0")]),
    # The simulator rejects objects stamped for devices, so it has its own
    # slice: the same code, stamped PLATFORM_IOSSIMULATOR (7).
    # x86_64 has no simulator stdlib: its macOS objects are restamped first.
    "ios-simulator": dict(kind="macho", about="iOS Simulator 13, arm64 + x86_64 in one archive", slices=[
        dict(triple=APPLE_ARM64, arch="arm64", cflags=APPLE_ARM64_FLAGS, platform="ios-simulator", minimum="13.0"),
        dict(triple="x86_64-apple-macos26", arch="x86_64", platform="ios-simulator", minimum="13.0",
             restamp=True)]),
    "macos": dict(kind="macho", about="macOS 10.15, arm64 + x86_64 in one archive", slices=[
        dict(triple=APPLE_ARM64, arch="arm64", cflags=APPLE_ARM64_FLAGS, platform="macos", minimum="11.0"),
        dict(triple="x86_64-apple-macos26", arch="x86_64", platform="macos", minimum="10.15")]),
    "tvos-arm64": dict(kind="macho", about="tvOS 13", slices=[
        dict(triple=APPLE_ARM64, arch="arm64", cflags=APPLE_ARM64_FLAGS, platform="tvos", minimum="13.0")]),
    "watchos-arm64": dict(kind="macho", about="watchOS 6 on arm64 hardware (arm64_32 watches use App.wasm)", slices=[
        dict(triple=APPLE_ARM64, arch="arm64", cflags=APPLE_ARM64_FLAGS, platform="watchos", minimum="6.0")]),
    "visionos-arm64": dict(kind="macho", about="visionOS 1", slices=[
        dict(triple=APPLE_ARM64, arch="arm64", cflags=APPLE_ARM64_FLAGS, platform="xros", minimum="1.0")]),
    # shared: the slice is libapp.so, for a runner to load, and not libapp.a.
    "linux-arm64": dict(kind="elf", triple="aarch64-none-none-elf", concurrency=AARCH64_LINUX,
                        support=["math.c"], shared=True, about="Linux arm64, libc-agnostic"),
    "linux-armv7": dict(kind="elf", triple="armv7-none-none-eabi", cflags=ARMV7_HARD, shared=True,
                        support=["armv7-eabi.c", "math.c"], about="Linux armv7 hard-float, libc-agnostic"),
    "linux-x86_64": dict(kind="elf", triple="x86_64-unknown-none-elf", cpu="nehalem", concurrency=X86_64_LINUX,
                         support=["x86_64-half.c", "math.c"], shared=True,
                         about="Linux x86_64 (x86-64-v2: SSE4.2, POPCNT), libc-agnostic"),
    # file_format: what `llvm-objdump -f` must say of the sealed object, for
    # a target whose byte order or width a mistake would change.
    "linux-ppc7400": dict(kind="elf", triple="powerpc-unknown-none-elf", cpu="7400", concurrency=PPC32_LINUX,
                          toolchain=SWIFT_LINUX, file_format="elf32-powerpc", shared=True,
                          support=["ppc32.c", "math.c"],
                          about="Linux on a G4 (ppc7400, AltiVec), 32-bit big-endian; swift-linux's toolchain"),
    # no_altivec: refused if anything in it, the standard library included,
    # uses AltiVec.
    "linux-ppc750": dict(kind="elf", triple="powerpc-unknown-none-elf", cpu="750", cflags=["-mno-altivec"],
                         concurrency=PPC32_LINUX, toolchain=SWIFT_LINUX, file_format="elf32-powerpc", shared=True,
                         no_altivec=True,
                         support=["ppc32.c", "math.c"],
                         about="Linux on a G3 (ppc750, no AltiVec), 32-bit big-endian; swift-linux's G3 toolchain"),
    "android-arm64-v8a": dict(kind="elf", triple="aarch64-none-none-elf", concurrency=AARCH64_LINUX,
                              support=["math.c"], about="Android arm64-v8a"),
    "android-armeabi-v7a": dict(kind="elf", triple="armv7-none-none-eabi", cflags=ARMV7_SOFTFP,
                                support=["armv7-eabi.c", "math.c"], about="Android armeabi-v7a (softfp)"),
    "android-x86_64": dict(kind="elf", triple="x86_64-unknown-none-elf", cpu="nehalem", concurrency=X86_64_LINUX,
                           support=["x86_64-half.c", "math.c"],
                           about="Android x86_64 (SSE4.2 and POPCNT, as the ABI requires)"),
}

PLATFORM_GROUPS = {
    "wasm": ["wasm32"],
    "ios": ["ios-armv7", "ios-arm64", "ios-simulator"],
    "macos": ["macos"],
    "tvos": ["tvos-arm64"],
    "watchos": ["watchos-arm64"],
    "visionos": ["visionos-arm64"],
    "linux": ["linux-arm64", "linux-armv7", "linux-x86_64", "linux-ppc7400", "linux-ppc750"],
    "android": ["android-arm64-v8a", "android-armeabi-v7a", "android-x86_64"],
}


class BuildError(Exception):
    pass


# Packages add what only an Embedded build needs behind this variable, as
# CoreModel does its Foundation replacement. The guest's package graph is
# read with it set. The build machine's own build, for macro plugins, runs
# without it: those dependencies needn't build for the build machine, and
# may refuse to (a higher platform minimum than the package's).
EMBEDDED_VARIABLE = "SWIFT_EMBEDDED"
GUEST_ENVIRONMENT = dict(os.environ, **{EMBEDDED_VARIABLE: "1"})
HOST_ENVIRONMENT = {key: value for key, value in os.environ.items() if key != EMBEDDED_VARIABLE}



class ToolchainMissing(BuildError):
    """A target's toolchain isn't installed: a platform group skips the
    target, and naming it alone is an error."""

def run(arguments, cwd=None, quiet=False, filter_warnings=(), environment=None):
    """Runs a command; raises BuildError with its output on failure."""
    result = subprocess.run([str(a) for a in arguments], cwd=cwd, capture_output=True, text=True, env=environment)
    output = (result.stdout + result.stderr).strip()
    if result.returncode != 0:
        raise BuildError(f"{' '.join(str(a) for a in arguments[:3])} … failed:\n{output}")
    if output and not quiet:
        lines = [line for line in output.splitlines() if not any(w in line for w in filter_warnings)]
        if lines:
            print("\n".join(lines))
    return result.stdout


# ---------------------------------------------------------------------------
# Toolchain
# ---------------------------------------------------------------------------

class Toolchain:

    def __init__(self, package=None, usr=None):
        """The toolchain `swift` runs in `package`, or the one at `usr`."""
        if usr is None:
            info = json.loads(run(["swift", "-print-target-info"], cwd=package, quiet=True))
            resources = Path(info["paths"]["runtimeResourcePath"])
            self.usr = resources.parent.parent
            version = run(["swift", "--version"], cwd=package, quiet=True)
        else:
            self.usr = Path(usr)
            version = run([self.usr / "bin" / "swiftc", "--version"], quiet=True)
        self.bin = self.usr / "bin"
        match = re.search(r"Swift version (\d+\.\d+(?:\.\d+)?)", version)
        self.version = match.group(1) if match else ""

    def tool(self, name):
        path = self.bin / name
        if not path.exists():
            raise BuildError(f"{name} not found in {self.bin}")
        return path

    @property
    def embedded_directory(self):
        """The toolchain's Embedded Swift modules and runtime libraries."""
        return self.usr / "lib" / "swift" / "embedded"

    def embedded_directories(self):
        """Where Embedded modules and runtimes are found: the toolchain's
        own, then a copy of another toolchain's for the same version
        (Scripts/fetch-embedded-linux.sh)."""
        directories = [self.embedded_directory]
        extra = embedded_cache(self.version)
        if extra.is_dir():
            directories.append(extra)
        return directories

    def embedded_library(self, triple, name):
        """A prebuilt Embedded runtime library for a triple, if there is one."""
        for directory in self.embedded_directories():
            path = directory / normalize_embedded(triple) / f"lib{name}.a"
            if path.exists():
                return path
        return None

    def embedded_modules(self, triple, module="Swift"):
        """The Embedded directory holding a module for a triple, if any."""
        for directory in self.embedded_directories():
            if (directory / f"{module}.swiftmodule" / f"{normalize_embedded(triple)}.swiftmodule").exists():
                return directory
        return None

    def wasm_sdk(self):
        """The wasm32-unknown-wasip1 directory of the matching Swift SDK."""
        if "RT_WASM_SDK" in os.environ:
            return Path(os.environ["RT_WASM_SDK"])
        roots = [Path.home() / "Library/org.swift.swiftpm/swift-sdks", Path.home() / ".swiftpm/swift-sdks"]
        for root in roots:
            for bundle in sorted(root.glob(f"swift-{self.version}-RELEASE_wasm.artifactbundle")):
                for candidate in bundle.glob("*/wasm32-unknown-wasip1"):
                    if (candidate / "embedded-swift-sdk.json").exists():
                        return candidate
        raise ToolchainMissing(
            f"no Embedded wasm Swift SDK for Swift {self.version}; install it with "
            "`swift sdk install <swift.org wasm SDK URL> --checksum <checksum>` or set RT_WASM_SDK")


def toolchain_candidates(name):
    """Where another toolchain may be: $RT_SWIFT_LINUX_TOOLCHAIN, then an
    installed one by its name. Each is a toolchain directory or its `usr`."""
    candidates = []
    if name == SWIFT_LINUX and SWIFT_LINUX_ENVIRONMENT in os.environ:
        candidates.append(Path(os.environ[SWIFT_LINUX_ENVIRONMENT]))
    candidates += sorted((Path.home() / "Library/Developer/Toolchains").glob(f"{name}*.xctoolchain"))
    candidates += sorted(Path("/opt").glob(f"{name}*"))
    return candidates


def find_toolchain(name, triples):
    """The first toolchain by that name with Embedded Swift for one of
    `triples`, or None."""
    for candidate in toolchain_candidates(name):
        usr = candidate / "usr" if (candidate / "usr" / "bin" / "swiftc").exists() else candidate
        if not (usr / "bin" / "swiftc").exists():
            continue
        toolchain = Toolchain(usr=usr)
        if any(toolchain.embedded_modules(triple) for triple in triples):
            return toolchain
    return None


def embedded_cache(version):
    """Embedded modules and runtimes copied from another toolchain."""
    if "RT_EMBEDDED_DIR" in os.environ:
        return Path(os.environ["RT_EMBEDDED_DIR"])
    cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    return cache / "appruntime" / f"swift-{version}" / "embedded"


def normalize_embedded(triple):
    """Embedded stdlib directory names drop the OS version."""
    return re.sub(r"(ios|macos|tvos|watchos|xros)\d+(\.\d+)*$", r"\1", triple)


# ---------------------------------------------------------------------------
# Package graph
# ---------------------------------------------------------------------------

class Target:

    def __init__(self, package_path, description):
        self.name = description["name"]
        self.c99name = GUEST_MODULE_NAMES.get(self.name, description.get("c99name", self.name))
        self.type = description["type"]
        self.is_swift = description["module_type"] == "SwiftTarget"
        self.path = Path(package_path) / description["path"]
        self.sources = [self.path / source for source in description.get("sources", [])]
        self.target_dependencies = description.get("target_dependencies", [])
        self.product_dependencies = description.get("product_dependencies", [])
        self.package_path = Path(package_path)
        self.traits = []
        self.experimental_features = []


# Default traits guest builds leave off. swift-embedded-foundation's
# FloatingPointParsingShims supplies the C parsing functions older standard
# libraries call; this toolchain's parses in Swift, and the shims don't
# compile for x86_64 Apple triples, which have no Float16. swift-png's
# SystemZlib links the system's zlib, which a guest can't; without it,
# swift-png inflates with swift-zlib, in Swift.
GUEST_DISABLED_TRAITS = {"FloatingPointParsingShims", "SystemZlib"}


def default_traits(manifest, requested=None):
    """The traits a package enables, including the ones they enable.

    `requested` is the union of the traits the package's dependents ask for
    in `.package(..., traits: [...])`, where "default" stands for the
    package's default traits; None (the root package) means the defaults.
    Guest builds leave out GUEST_DISABLED_TRAITS; SwiftPM passes enabled
    traits to the package's own targets as compilation conditions.
    """
    traits = {trait["name"]: trait for trait in manifest.get("traits", [])}
    enabled = set()
    if requested is None:
        requested = {"default"}
    pending = [name for name in requested if name != "default"]
    if "default" in requested:
        pending += traits.get("default", {}).get("enabledTraits", [])
    while pending:
        name = pending.pop()
        if name not in enabled and name not in GUEST_DISABLED_TRAITS:
            enabled.add(name)
            pending.extend(traits.get(name, {}).get("enabledTraits", []))
    return enabled


def disabled_trait_dependencies(manifest, enabled):
    """Dependencies gated on traits the package doesn't enable.

    `swift package describe` lists them unconditionally, but a trait that's
    off means the dependency isn't part of the build.
    """
    disabled = {}
    for target in manifest.get("targets", []):
        for dependency in target.get("dependencies", []):
            for details in dependency.values():
                condition = next((d for d in details if isinstance(d, dict)), None) if details else None
                traits = (condition or {}).get("traits") or []
                if traits and not enabled.intersection(traits):
                    disabled.setdefault(target["name"], set()).add(details[0])
    return disabled


def enabled_trait_dependencies(manifest, enabled):
    """Dependencies gated on traits that are enabled, as (kind, name) per target."""
    gated = {}
    for target in manifest.get("targets", []):
        for dependency in target.get("dependencies", []):
            for kind, details in dependency.items():
                condition = next((d for d in details if isinstance(d, dict)), None) if details else None
                traits = (condition or {}).get("traits") or []
                if traits and enabled.intersection(traits):
                    gated.setdefault(target["name"], []).append((kind, details[0]))
    return gated


def experimental_features(manifest):
    """The experimental features each target enables without a condition,
    as `.enableExperimentalFeature("Lifetimes")` does for BinaryParsing.

    Embedded is left out: every guest target is compiled with it. A feature
    enabled only on some platforms or configurations is left out too, since
    a guest is none of the platforms SwiftPM names.
    """
    features = {}
    for target in manifest.get("targets", []):
        for setting in target.get("settings", []):
            if setting.get("tool") != "swift" or setting.get("condition"):
                continue
            feature = setting.get("kind", {}).get("enableExperimentalFeature", {}).get("_0")
            if feature and feature != "Embedded":
                features.setdefault(target["name"], []).append(feature)
    return features


class PackageGraph:
    """The package's targets and products, and its dependencies'.

    SwiftPM resolves the dependencies, unless `dependencies` gives them:
    checkouts, as `identity=path` or a path whose package's name is its
    identity. The graph is then read offline, from each manifest alone
    (`swift package dump-package`), with nothing fetched or resolved, as a
    build without the network (a system image's) needs. A dependency that
    isn't given is left out, and is an error only if the product uses it.
    """

    def __init__(self, root, dependencies=None):
        self.root = Path(root).resolve()
        self.targets = {}    # (package path, name) -> Target
        self.products = {}   # product name -> (package path, [target names])
        self.uses_build_plugins = False
        self.packages = {}   # path -> (description, manifest)
        self.offline = dependencies is not None
        self.load(self.root)
        paths = {}           # identity -> path
        if self.offline:
            for entry in dependencies:
                identity, _, location = entry.rpartition("=")
                path = Path(location).resolve()
                self.load(path)
                paths[(identity or self.packages[path][1]["name"]).lower()] = path
        else:
            resolved = json.loads(run(["swift", "package", "show-dependencies", "--format", "json"], cwd=self.root,
                                      quiet=True, environment=GUEST_ENVIRONMENT))
            pending = list(resolved.get("dependencies", []))
            while pending:
                dependency = pending.pop()
                paths[dependency["identity"]] = Path(dependency["path"])
                self.load(Path(dependency["path"]))
                pending.extend(dependency.get("dependencies", []))
        # The traits each dependency is asked for, by every package that depends on it.
        requested = {}
        for _, manifest in self.packages.values():
            for dependency in manifest.get("dependencies", []):
                for entries in dependency.values():
                    for entry in entries:
                        path = paths.get(entry.get("identity"))
                        if path is None:
                            continue
                        names = entry.get("traits")
                        names = {"default"} if names is None else {trait["name"] for trait in names}
                        requested.setdefault(path, set()).update(names)
        for path, (description, manifest) in self.packages.items():
            self.add(path, description, manifest, requested.get(path))

    def load(self, path):
        if path in self.packages:
            return
        manifest = json.loads(run(["swift", "package", "dump-package"], cwd=path, quiet=True, environment=GUEST_ENVIRONMENT))
        if self.offline:
            description = describe_offline(path, manifest)
        else:
            description = json.loads(run(["swift", "package", "describe", "--type", "json"], cwd=path, quiet=True,
                                         environment=GUEST_ENVIRONMENT))
        self.packages[path] = (description, manifest)

    def add(self, path, description, manifest, requested):
        enabled = default_traits(manifest, requested)
        disabled = disabled_trait_dependencies(manifest, enabled)
        traits = sorted(enabled)
        gated = enabled_trait_dependencies(manifest, enabled)
        features = experimental_features(manifest)
        target_names = {target["name"] for target in description["targets"]}
        for target in description["targets"]:
            model = Target(path, target)
            model.traits = traits
            model.experimental_features = features.get(model.name, [])
            excluded = disabled.get(model.name, set())
            model.target_dependencies = [d for d in model.target_dependencies if d not in excluded]
            model.product_dependencies = [d for d in model.product_dependencies if d not in excluded]
            # `describe` evaluates the package with its default traits, so it
            # leaves out dependencies gated on a trait a dependent enabled.
            for kind, name in gated.get(model.name, []):
                if kind == "target" or (kind == "byName" and name in target_names):
                    if name not in model.target_dependencies:
                        model.target_dependencies.append(name)
                elif name not in model.product_dependencies:
                    model.product_dependencies.append(name)
            self.targets[(path, target["name"])] = model
        for product in description["products"]:
            self.products.setdefault(product["name"], (path, product["targets"]))

    def generated_sources(self, target):
        """Swift sources a build-tool plugin generated for `target` during the host build."""
        outputs = self.root / ".build/plugins/outputs" / target.package_path.name.lower() / target.name / "destination"
        return sorted(outputs.glob("*/*.swift"))

    def closure(self, product):
        """Targets of a product in dependency order, plus the macro targets they use."""
        if product not in self.products:
            raise BuildError(f"no product named {product}")
        package, names = self.products[product]
        ordered, macros, visiting = [], [], set()

        def visit(target):
            key = (target.package_path, target.name)
            if key in visiting:
                return
            visiting.add(key)
            if target.type == "macro":
                macros.append(target)
                return
            if target.type == "plugin":
                self.uses_build_plugins = True
            if target.type in ("plugin", "executable", "test"):
                return  # build tools, not guest code
            for name in target.target_dependencies:
                visit(self.targets[(target.package_path, name)])
            for name in target.product_dependencies:
                if name not in self.products:
                    raise BuildError(f"{target.name} uses the product {name}, which no package given has")
                dependency_package, dependency_targets = self.products[name]
                for dependency in dependency_targets:
                    visit(self.targets[(dependency_package, dependency)])
            ordered.append(target)

        for name in names:
            visit(self.targets[(package, name)])
        return ordered, macros


# Where SwiftPM looks for a target's sources when the manifest gives no path.
DEFAULT_TARGET_DIRECTORIES = {"test": "Tests", "plugin": "Plugins"}
SOURCE_SUFFIXES = {".swift", ".c", ".s", ".S"}


def describe_offline(path, manifest):
    """What `swift package describe` says of a package, from its manifest
    alone: SwiftPM's describe resolves the dependencies first, which an
    offline build can't. Each target's sources are the files under its
    directory, or under its `sources`, less its `exclude` and `resources`.
    """
    names = {target["name"] for target in manifest.get("targets", [])}
    targets = []
    for target in manifest.get("targets", []):
        kind = target["type"]
        directory = target.get("path") or f"{DEFAULT_TARGET_DIRECTORIES.get(kind, 'Sources')}/{target['name']}"
        root = path / directory
        excluded = [root / item for item in target.get("exclude", [])]
        excluded += [root / resource["path"] for resource in target.get("resources", [])]
        roots = [root / item for item in target["sources"]] if target.get("sources") else [root]
        sources = []
        for item in roots:
            for file in sorted([item] if item.is_file() else item.rglob("*")):
                if (file.is_file() and file.suffix in SOURCE_SUFFIXES
                        and not any(file == e or e in file.parents for e in excluded)):
                    sources.append(str(file.relative_to(root)))
        target_dependencies, product_dependencies = [], []
        for dependency in target.get("dependencies", []):
            for kind_of, details in dependency.items():
                name = details[0]
                if kind_of == "target" or (kind_of == "byName" and name in names):
                    target_dependencies.append(name)
                else:
                    product_dependencies.append(name)
        swift = kind == "macro" or any(source.endswith(".swift") for source in sources)
        targets.append({
            "name": target["name"],
            "c99name": re.sub(r"[^A-Za-z0-9_]", "_", target["name"]),
            "type": {"regular": "library"}.get(kind, kind),
            "module_type": "SwiftTarget" if swift else "ClangTarget",
            "path": directory,
            "sources": sources,
            "target_dependencies": target_dependencies,
            "product_dependencies": product_dependencies,
        })
    products = [{"name": product["name"], "targets": product["targets"]} for product in manifest.get("products", [])]
    return {"name": manifest["name"], "targets": targets, "products": products}


# ---------------------------------------------------------------------------
# Compilation
# ---------------------------------------------------------------------------

class Compiler:
    """Compiles every target of a closure for one triple into objects."""

    def __init__(self, toolchain, graph, product, triple, output, cflags=(), features=(), wasm_sdk=None, cpu=None, defines=(),
                 module_paths=()):
        self.cpu = cpu
        self.module_paths = list(module_paths)
        self.defines = list(defines)
        self.toolchain = toolchain
        self.graph = graph
        self.product = product
        self.triple = triple
        self.output = Path(output)
        self.cflags = list(cflags)
        self.features = list(features)
        self.wasm_sdk = wasm_sdk

    def common_c_flags(self):
        flags = ["-target", self.triple, "-Os", "-fPIC", "-fno-stack-protector", "-D__EMBEDDED_SWIFT__"] + self.cflags
        # C sees the same defines as Swift (CRuntime's executor.c checks
        # EMBEDDED_NO_CONCURRENCY).
        flags += [f"-D{define}" for define in self.defines]
        if self.cpu:
            # Clang takes PowerPC's CPU as -mcpu, and the others' as -march.
            flags.append(f"-mcpu={self.cpu}" if self.triple.startswith("powerpc") else f"-march={self.cpu}")
        if self.wasm_sdk:
            flags += ["--sysroot", self.wasm_sdk / "WASI.sdk"]
        else:
            flags.append("-ffreestanding")
        for feature in self.features:
            flags += ["-Xclang", "-target-feature", "-Xclang", feature]
        return flags

    def swift_flags(self):
        flags = [
            "-target", self.triple,
            "-enable-experimental-feature", "Embedded",
            "-wmo", "-parse-as-library", "-Osize", "-swift-version", "6",
            "-Xfrontend", "-disable-stack-protector",
            "-D", "SWIFT_PACKAGE",
            "-I", self.output,
        ]
        if self.cpu:
            flags += ["-target-cpu", self.cpu]
        for path in self.module_paths:
            flags += ["-I", path]
        for define in self.defines:
            flags += ["-D", define]
        if NO_CONCURRENCY[0] not in self.defines:
            # Embedded Swift doesn't import the concurrency module by
            # itself, and packages written for SwiftPM's Embedded builds
            # (CoreModel) use `async` without importing it.
            flags += ["-Xfrontend", "-import-module", "-Xfrontend", "_Concurrency"]
        if self.wasm_sdk:
            flags += ["-sdk", self.wasm_sdk / "WASI.sdk",
                      "-resource-dir", self.wasm_sdk / "swift.xctoolchain/usr/lib/swift"]
        for flag in self.common_c_flags():
            if not str(flag).startswith(("-march=", "-mcpu=")):
                flags += ["-Xcc", flag]
        return flags

    def compile_support(self, names):
        """Runtime support objects sealed into the slice (Scripts/support)."""
        objects = []
        for name in names:
            obj = self.output / f"support-{Path(name).stem}.o"
            run([self.toolchain.tool("clang"), *self.common_c_flags(), "-c", SUPPORT / name, "-o", obj])
            objects.append(obj)
        return objects

    def compile(self, targets, plugins):
        self.output.mkdir(parents=True, exist_ok=True)
        objects, module_maps = [], []
        for target in targets:
            if target.is_swift:
                objects.append(self.compile_swift(target, plugins, module_maps))
            else:
                objects += self.compile_c(target, module_maps)
        return objects

    def compile_c(self, target, module_maps):
        include = target.path / "include"
        module_map = include / "module.modulemap"
        if not module_map.exists():
            module_map = self.output / f"{target.c99name}.modulemap"
            module_map.write_text(f'module {target.c99name} {{\n    umbrella "{include}"\n    export *\n}}\n')
        module_maps.append((include, module_map))
        objects = []
        for source in target.sources:
            if source.suffix not in (".c", ".s", ".S"):
                continue
            obj = self.output / f"{target.c99name}-{source.stem}.o"
            run([self.toolchain.tool("clang"), *self.common_c_flags(), "-I", include, "-I", target.path,
                 "-c", source, "-o", obj])
            objects.append(obj)
        return objects

    def compile_swift(self, target, plugins, module_maps):
        sources = [s for s in target.sources if s.suffix == ".swift"]
        sources += self.graph.generated_sources(target)
        obj = self.output / f"{target.c99name}.o"
        flags = self.swift_flags()
        flags += ["-package-name", target.package_path.name.lower()]
        for trait in target.traits:
            flags += ["-D", trait]
        for feature in target.experimental_features:
            flags += ["-enable-experimental-feature", feature]
        for include, module_map in module_maps:
            flags += ["-Xcc", f"-I{include}", "-Xcc", f"-fmodule-map-file={module_map}"]
        for plugin, module in plugins:
            if module is None:
                flags += ["-load-plugin-library", plugin]
            else:
                flags += ["-load-plugin-executable", f"{plugin}#{module}"]
        run([self.toolchain.tool("swiftc"), *flags, "-module-name", target.c99name, *sources,
             "-emit-module", "-emit-module-path", self.output / f"{target.c99name}.swiftmodule",
             "-c", "-o", obj], filter_warnings=("remark:", *LIBC_WARNINGS))
        return obj


# ELF's e_machine for the Linux machines a build runs on.
ELF_MACHINES = {"x86_64": 62, "aarch64": 183, "arm64": 183}


def runs_here(path):
    """Whether an executable is for this machine.

    A Mac and a Linux container can share a package's `.build` (the
    repository mounted in Docker), so a plugin built on one sits beside the
    other's: Mach-O on Darwin, ELF of this machine's architecture elsewhere.
    """
    with open(path, "rb") as file:
        header = file.read(20)
    if sys.platform == "darwin":
        return header[:4] in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe")
    if len(header) < 20 or header[:4] != b"\x7fELF":
        return False
    machine = struct.unpack("<H" if header[5] == 1 else ">H", header[18:20])[0]
    return machine == ELF_MACHINES.get(os.uname().machine)


def build_plugins(graph, product, macros, plugin_path=None):
    """Builds the product's macro plugins for the build machine, or, with
    `plugin_path`, finds them there already built, as libraries
    (lib<module>.so) the compiler loads."""
    if not macros and not graph.uses_build_plugins:
        return []
    if plugin_path is not None:
        if graph.uses_build_plugins:
            raise BuildError("the product uses build-tool plugins, which only SwiftPM's build runs")
        plugins = []
        for macro in macros:
            library = Path(plugin_path) / f"lib{macro.c99name}{'.dylib' if sys.platform == 'darwin' else '.so'}"
            if not library.exists():
                raise BuildError(f"macro plugin {macro.name} isn't in {plugin_path}")
            plugins.append((library, None))
        return plugins
    if graph.offline:
        raise BuildError("an offline build needs its macro plugins built: --plugin-path")
    run(["swift", "build", "--product", product], cwd=graph.root, quiet=True, environment=HOST_ENVIRONMENT)
    plugins = []
    for macro in macros:
        candidates = [p for name in (macro.name, f"{macro.name}-tool") for p in (graph.root / ".build").rglob(name)
                      if p.is_file() and os.access(p, os.X_OK) and runs_here(p)]
        if not candidates:
            raise BuildError(f"macro plugin {macro.name} was not built")
        plugins.append((max(candidates, key=lambda p: p.stat().st_mtime), macro.c99name))
    return plugins


# ---------------------------------------------------------------------------
# Sealing and checks (§7.5)
# ---------------------------------------------------------------------------

def has_concurrency(toolchain, triple):
    """Whether there is an Embedded concurrency module and runtime for a triple."""
    return (toolchain.embedded_library(triple, "swift_Concurrency") is not None
            and toolchain.embedded_modules(triple, "_Concurrency") is not None)


def runtime_libraries(toolchain, triple, concurrency, output):
    """The Embedded runtime libraries a slice links, without their debug info.

    The prebuilt runtimes carry DWARF (megabytes, for the ELF concurrency
    runtime); the guest's own objects keep theirs.
    """
    names = ["swiftUnicodeDataTables"]
    if concurrency:
        names.append("swift_Concurrency")
    libraries = []
    for library in (toolchain.embedded_library(triple, name) for name in names):
        if library:
            stripped = output / library.name
            run([toolchain.tool("llvm-objcopy"), "--strip-debug", library, stripped])
            libraries.append(stripped)
    return libraries


def seal_elf(toolchain, objects, libraries, output):
    sealed = output / "app.o"
    run([toolchain.tool("ld.lld"), "-r", "-o", sealed, *objects, *libraries])
    run([toolchain.tool("llvm-objcopy"), *[f"--keep-global-symbol={s}" for s in GUEST_EXPORTS], sealed])
    return sealed


# LC_BUILD_VERSION platform numbers (<mach-o/loader.h>), for restamping.
MACHO_PLATFORMS = {"ios-simulator": 7}


def restamp_macho(path, platform, minimum):
    """Rewrites the LC_BUILD_VERSION of an object, or of every object in an
    archive, in place: platform, minimum OS, and no SDK.

    ld won't link objects built for one platform into another, and `vtool`
    can't rewrite objects, whose load commands have no room to grow. The
    command keeps its size, so archive offsets stay valid.
    """
    data = bytearray(Path(path).read_bytes())
    major, _, minor = minimum.partition(".")
    version = (int(major) << 16) | (int(minor or 0) << 8)

    def patch(start):
        magic, = struct.unpack_from("<I", data, start)
        if magic != 0xFEEDFACF:  # 64-bit little-endian Mach-O
            return 0
        ncmds, = struct.unpack_from("<I", data, start + 16)
        offset, patched = start + 32, 0
        for _ in range(ncmds):
            command, size = struct.unpack_from("<II", data, offset)
            if command == 0x32:  # LC_BUILD_VERSION
                struct.pack_into("<III", data, offset + 8, platform, version, 0)
                patched += 1
            elif command in (0x24, 0x25, 0x2F, 0x30):  # LC_VERSION_MIN_*
                raise BuildError(f"{path}: LC_VERSION_MIN can't be restamped")
            offset += size
        return patched

    if data.startswith(b"!<arch>\n"):
        offset, patched = 8, 0
        while offset + 60 <= len(data):
            name = data[offset:offset + 16].decode("ascii").strip()
            size = int(data[offset + 48:offset + 58].decode("ascii").strip())
            start = offset + 60
            if name.startswith("#1/"):  # BSD long name, stored before the data
                start += int(name[3:])
            patched += patch(start)
            offset += 60 + size + (size & 1)
    else:
        patched = patch(0)
    if not patched:
        raise BuildError(f"{path}: no LC_BUILD_VERSION to restamp")
    Path(path).write_bytes(data)


def seal_macho(toolchain, objects, libraries, output, slice_config):
    sealed = output / f"app-{slice_config['arch']}.o"
    if slice_config.get("restamp"):
        platform = MACHO_PLATFORMS[slice_config["platform"]]
        for path in [*objects, *libraries]:
            restamp_macho(path, platform, slice_config["minimum"])
    exports = output / "exports.txt"
    exports.write_text("".join(f"_{s}\n" for s in GUEST_EXPORTS))
    minimum = slice_config["minimum"]
    sections = []
    manifest = slice_config.get("manifest")  # rt.manifest's bytes
    if manifest is not None:
        manifest_file = output / "rt.manifest.json"
        manifest_file.write_bytes(manifest)
        sections = ["-sectcreate", "__DATA", "__rt_manifest", manifest_file]
    run(["xcrun", "ld", "-r", "-arch", slice_config["arch"],
         "-platform_version", slice_config["platform"], minimum, minimum, *sections,
         "-exported_symbols_list", exports, *objects, *libraries, "-o", sealed],
        filter_warnings=("no platform load command", "was built for newer"))
    return sealed


SHARED_LIBRARY = "libapp.so"

# Dynamic entries that make a loader run the library's code as it loads.
RUNS_ON_LOAD = ("INIT", "INIT_ARRAY", "PREINIT_ARRAY")
DF_TEXTREL, DF_BIND_NOW = 0x4, 0x8


def link_shared(toolchain, sealed, output):
    """Links a sealed ELF object into libapp.so, for a runner to load (§7.6).

    The library names no other library. What it leaves undefined is the
    allowed set, which the runner's process supplies when it loads it: so
    it holds no libc's name and no symbol versions, and the same file loads
    under any runner whose ABI has what it uses.

    - `-z now`: every symbol binds as the library loads, so one the runner
      lacks fails the launch by name, not a call made later.
    - `-Bsymbolic`: the guest's own exports bind inside it, whatever else
      the process defines by those names.
    - `-z text`: refuses relocations in code, which would stop it being
      shared between processes.
    - `--hash-style=both`: for loaders with only one kind of lookup.
    - `--strip-all`: it's what a device installs. app.o keeps the symbols
      and the debug info.

    Sections aren't collected: `.rt_abi` is referenced by nothing.
    """
    shared = output / SHARED_LIBRARY
    run([toolchain.tool("ld.lld"), "-shared", "-o", shared, sealed,
         "-Bsymbolic", "-z", "now", "-z", "text", "--hash-style=both", "--strip-all"])
    return shared


def symbols(toolchain, obj, undefined, dynamic=False):
    flags = ["--undefined-only"] if undefined else ["--defined-only", "--extern-only"]
    if dynamic:
        flags.append("--dynamic")
    names = run([toolchain.tool("llvm-nm"), *flags, "--format=just-symbols", obj], quiet=True).split()
    return sorted(set(names))


def undefined_problems(names, macho):
    """What's wrong with the symbols a slice leaves undefined (§7.5)."""
    problems = []
    for symbol in names:
        if symbol in GUEST_EXPORTS:
            problems.append(f"guest export {symbol} is undefined")
        elif GLIBC_ONLY.search(symbol):
            problems.append(f"glibc-only reference {symbol}")
        elif re.match(r"gl[A-Z]", symbol) and symbol not in GL_FUNCTIONS:
            problems.append(f"{symbol} isn't in OpenGL ES 2.0 under WebGL 1 rules (Scripts/gles2.py)")
        elif not (ALLOWED_UNDEFINED.match(symbol)
                  or (macho and ALLOWED_APPLE.match(symbol))
                  or (not macho and ALLOWED_ARM_EABI.match(symbol))):
            problems.append(f"undefined symbol outside the allowed set: {symbol}")
    return problems


def dynamic_problems(headers):
    """What's wrong with a shared library's `llvm-objdump -p` output."""
    problems = []
    program, _, dynamic = headers.partition("Dynamic Section:")
    entries = [line.split(None, 1) for line in dynamic.splitlines() if line.strip()]
    flags = 0
    for tag, value in ((e[0], e[1].strip() if len(e) > 1 else "") for e in entries):
        if tag == "NEEDED":
            problems.append(f"it needs {value}: a runner supplies everything it uses")
        elif tag == "TEXTREL":
            flags |= DF_TEXTREL
        elif tag == "FLAGS":
            flags |= int(value, 16)
        elif tag in RUNS_ON_LOAD:
            problems.append(f"it runs code as it loads ({tag}), before rt_main")
    if flags & DF_TEXTREL:
        problems.append("it has relocations in code")
    if not flags & DF_BIND_NOW:
        problems.append("it doesn't bind its symbols as it loads (-z now)")
    if re.search(r"^\s*TLS\s", program, re.MULTILINE):
        problems.append("it has thread-local storage")
    return problems


def file_format_problems(toolchain, obj, expected):
    """Whether `llvm-objdump -f` names the object's format as `expected`:
    `elf32-powerpc` is 32-bit big-endian PowerPC, and not its little-endian
    or 64-bit kin."""
    if expected is None:
        return []
    found = re.search(r"file format (\S+)", run([toolchain.tool("llvm-objdump"), "-f", obj], quiet=True))
    format = found.group(1) if found else "unknown"
    return [] if format == expected else [f"it's {format}, not {expected}"]


# AltiVec's instructions and the VRSAVE register's moves, as llvm-objdump
# names them: a G3 has none of them.
ALTIVEC = re.compile(
    r"^\s*[0-9a-f]+:(?:\s+[0-9a-f]{2}){4}\s+"
    r"(v[a-z0-9.]+|lvx|lvxl|stvx|stvxl|lvsl|lvsr|lve[bhw]x|stve[bhw]x|mfvscr|mtvscr|"
    r"dss|dssall|dst|dstt|dstst|dststt|mfvrsave|mtvrsave)\b", re.MULTILINE)


def altivec_problems(toolchain, obj):
    """The first few AltiVec instructions in an object, for a slice that
    must run on a G3."""
    disassembly = run([toolchain.tool("llvm-objdump"), "-d", "--mcpu=7400", obj], quiet=True)
    found = sorted({match.group(1) for match in ALTIVEC.finditer(disassembly)})
    if not found:
        return []
    return [f"it has AltiVec instructions, which a G3 lacks: {', '.join(found[:5])}"]


def check_shared(toolchain, shared, manifest=None, file_format=None):
    """Returns a list of problems with a libapp.so."""
    problems = file_format_problems(toolchain, shared, file_format)
    problems += dynamic_problems(run([toolchain.tool("llvm-objdump"), "-p", shared], quiet=True))
    problems += undefined_problems(symbols(toolchain, shared, undefined=True, dynamic=True), macho=False)
    exported = symbols(toolchain, shared, undefined=False, dynamic=True)
    if exported != sorted(GUEST_EXPORTS):
        problems.append(f"exported symbols are {exported}, expected {list(GUEST_EXPORTS)}")
    if ".rt_abi" not in run([toolchain.tool("llvm-objdump"), "-h", shared], quiet=True):
        problems.append("missing .rt_abi section")
    if manifest is not None and dump_section(toolchain, shared, ".rt_manifest") != manifest:
        problems.append("the .rt_manifest section doesn't hold the manifest")
    return problems


def check_sealed(toolchain, obj, macho, manifest=None, file_format=None):
    """Returns a list of problems with a sealed object."""
    problems = file_format_problems(toolchain, obj, file_format)
    if manifest is not None:
        section = "__DATA,__rt_manifest" if macho else ".rt_manifest"
        if dump_section(toolchain, obj, section) != manifest:
            problems.append(f"the {section} section doesn't hold the manifest")
    strip = (lambda s: s[1:] if s.startswith("_") else s) if macho else (lambda s: s)
    problems += undefined_problems(map(strip, symbols(toolchain, obj, undefined=True)), macho)
    exported = [strip(s) for s in symbols(toolchain, obj, undefined=False)]
    if sorted(exported) != sorted(GUEST_EXPORTS):
        problems.append(f"exported symbols are {exported}, expected {list(GUEST_EXPORTS)}")
    headers = run([toolchain.tool("llvm-objdump"), "-h", obj], quiet=True)
    abi_section = "__rt_abi" if macho else ".rt_abi"
    if abi_section not in headers:
        problems.append(f"missing {abi_section} section")
    return problems


def archive(toolchain, obj, path):
    path.unlink(missing_ok=True)
    run([toolchain.tool("llvm-ar"), "rcs", path, obj])
    return path


# ---------------------------------------------------------------------------
# Metadata (§10)
# ---------------------------------------------------------------------------

def dump_section(toolchain, obj, section):
    out = obj.parent / (section.strip(".").replace(",", "_") + ".bin")
    out.unlink(missing_ok=True)
    try:
        run([toolchain.tool("llvm-objcopy"), f"--dump-section={section}={out}", obj, obj.parent / "dump.tmp"], quiet=True)
    except BuildError:
        return b""
    finally:
        (obj.parent / "dump.tmp").unlink(missing_ok=True)
    return out.read_bytes() if out.exists() else b""


def decode_contracts(data):
    """Decodes rt.contracts records (RuntimeABI.ContractMetadata)."""
    contracts, offset = [], 0

    def take(count):
        nonlocal offset
        if offset + count > len(data):
            raise BuildError("malformed rt.contracts section")
        value = data[offset:offset + count]
        offset += count
        return value

    def string():
        (length,) = struct.unpack("<H", take(2))
        return take(length).decode("utf-8")

    while offset < len(data):
        if data[offset] == 0:
            offset += 1
            continue
        if take(3) != b"RTC" or take(1)[0] != 1:
            raise BuildError("malformed rt.contracts section")
        kind = take(1)[0]
        (version,) = struct.unpack("<I", take(4))
        name, capability = string(), string()
        (count,) = struct.unpack("<H", take(2))
        methods = []
        for _ in range(count):
            method_kind = take(1)[0]
            methods.append(dict(key=string(), signature=string(), kind=method_kind))
        contracts.append(dict(name=name, kind="contract" if kind == 1 else "callback",
                              version=version, capability=capability or None, methods=methods))
    return contracts


# ---------------------------------------------------------------------------
# wasm32
# ---------------------------------------------------------------------------

def wasm_sections(data):
    """Imports, exports and custom section names of a wasm module."""
    def leb(i):
        result = shift = 0
        while True:
            byte = data[i]
            i += 1
            result |= (byte & 0x7F) << shift
            shift += 7
            if byte < 0x80:
                return result, i

    def name(i):
        length, i = leb(i)
        return data[i:i + length].decode(), i + length

    imports, exports, custom = [], [], []
    i = 8
    while i < len(data):
        section, i = data[i], i + 1
        size, i = leb(i)
        end = i + size
        if section == 0:
            custom.append(name(i)[0])
        elif section == 2:
            count, j = leb(i)
            for _ in range(count):
                module, j = name(j)
                field, j = name(j)
                kind, j = data[j], j + 1
                if kind == 0:
                    _, j = leb(j)
                elif kind in (1, 2):
                    if kind == 1:
                        j += 1
                    flags, j = leb(j)
                    _, j = leb(j)
                    if flags & 1:
                        _, j = leb(j)
                elif kind == 3:
                    j += 2
                imports.append(f"{module}.{field}")
        elif section == 7:
            count, j = leb(i)
            for _ in range(count):
                field, j = name(j)
                j += 1
                _, j = leb(j)
                exports.append(field)
        i = end
    return imports, exports, custom


def build_wasm(toolchain, graph, product, targets, plugins, output, contracts_section, manifest=None):
    sdk = toolchain.wasm_sdk()
    compiler = Compiler(toolchain, graph, product, TARGETS["wasm32"]["triple"], output, wasm_sdk=sdk)
    objects = compiler.compile(targets, plugins)
    linked = output / "App.linked.wasm"
    resources = sdk / "swift.xctoolchain/usr/lib/swift"
    run([toolchain.tool("swiftc"), "-target", "wasm32-unknown-wasip1", "-emit-executable",
         "-sdk", sdk / "WASI.sdk", "-sysroot", sdk / "WASI.sdk",
         "-resource-dir", resources, "-Xclang-linker", "-resource-dir", "-Xclang-linker", resources / "clang",
         "-static-stdlib", "-enable-experimental-feature", "Embedded",
         "-Xclang-linker", "-mexec-model=reactor",
         "-Xlinker", "--gc-sections",
         "-Xlinker", "-lswiftUnicodeDataTables", "-Xlinker", "-lswift_Concurrency",
         *objects, "-o", linked])
    wasm = output / "App.wasm"
    arguments = [toolchain.tool("llvm-objcopy"), "--strip-debug"]
    if contracts_section:
        section_file = output / "rt.contracts.bin"
        section_file.write_bytes(contracts_section)
        arguments += ["--add-section", f"rt.contracts={section_file}"]
    if manifest is not None:
        manifest_file = output / "rt.manifest.json"
        manifest_file.write_bytes(manifest)
        arguments += ["--add-section", f"rt.manifest={manifest_file}"]
    run([*arguments, linked, wasm])
    linked.unlink()

    imports, exports, custom = wasm_sections(wasm.read_bytes())
    problems = []
    for name in imports:
        if not (name.startswith("rt.") or name.startswith("wasi_snapshot_preview1.") or name in GL_IMPORTS):
            problems.append(f"import outside rt, WASI preview 1 and OpenGL ES 2.0: {name}")
    for name in ("_initialize", "rt_main", "rt_dispatch", "rt_finalize", "rt_alloc", "rt_free", "memory"):
        if name not in exports:
            problems.append(f"missing export {name}")
    if "_start" in exports:
        problems.append("module is a command (_start), not a reactor")
    if "rt.abi" not in custom:
        problems.append("missing rt.abi section")
    if manifest is not None and "rt.manifest" not in custom:
        problems.append("missing rt.manifest section")
    if problems:
        raise BuildError("App.wasm:\n  " + "\n  ".join(problems))
    return wasm


# ---------------------------------------------------------------------------
# Slices
# ---------------------------------------------------------------------------

class Builder:

    def __init__(self, package, product, dependencies=None, plugin_path=None):
        self.package = Path(package).resolve()
        self.product = product
        self.toolchain = Toolchain(self.package)
        self.graph = PackageGraph(self.package, dependencies)
        self.targets, macros = self.graph.closure(product)
        self.plugins = build_plugins(self.graph, product, macros, plugin_path)
        self.root = self.package / ".build" / "guest" / product
        self._contracts = None
        self._toolchains = {}
        # The canonical manifest JSON, embedded as rt.manifest in every slice.
        self.manifest = None

    def slice(self, target_id, output=None):
        """Builds one slice; returns the path of libapp.a, libapp.so or App.wasm."""
        config = TARGETS[target_id]
        output = Path(output) if output else self.root / target_id
        if output.exists():
            shutil.rmtree(output)
        output.mkdir(parents=True)
        print(f"==> {target_id}: {config['about']}")
        if config["kind"] == "wasm":
            return build_wasm(self.toolchain, self.graph, self.product, self.targets, self.plugins,
                              output, self.contracts_section(), self.manifest)
        if config["kind"] == "elf":
            return self.elf_slice(config, output)
        return self.macho_slice(config, output)

    def toolchain_for(self, config):
        """The toolchain a target builds with: the package's, or the one its
        entry names, which raises ToolchainMissing if it isn't installed."""
        name = config.get("toolchain")
        if name is None:
            return self.toolchain
        if name not in self._toolchains:
            triples = [config["triple"]] + ([config["concurrency"]["triple"]] if config.get("concurrency") else [])
            self._toolchains[name] = find_toolchain(name, triples)
        toolchain = self._toolchains[name]
        if toolchain is None:
            raise ToolchainMissing(
                f"{config['about']}: no {name} toolchain with Embedded Swift for {config['triple']}; "
                f"install it, or set {SWIFT_LINUX_ENVIRONMENT} to its directory")
        return toolchain

    def elf_slice(self, config, output):
        toolchain = self.toolchain_for(config)
        triple = config["triple"]
        cflags = list(config.get("cflags", ()))
        support = list(config.get("support", []))
        module_paths = []
        concurrency = has_concurrency(toolchain, triple)
        alternative = config.get("concurrency")
        if alternative and toolchain.embedded_modules(triple) is None and toolchain.embedded_modules(alternative["triple"]):
            # No freestanding standard library: the hosted triple's, as for
            # concurrency below.
            triple = alternative["triple"]
            cflags += alternative.get("cflags", [])
            support += alternative.get("support", [])
            concurrency = has_concurrency(toolchain, triple)
            modules = toolchain.embedded_modules(triple)
            if modules != toolchain.embedded_directory:
                module_paths.append(modules)
            alternative = None
        if not concurrency and alternative:
            if has_concurrency(toolchain, alternative["triple"]):
                triple = alternative["triple"]
                cflags += alternative.get("cflags", [])
                support += alternative.get("support", [])
                modules = toolchain.embedded_modules(triple)
                if modules != toolchain.embedded_directory:
                    module_paths.append(modules)
                concurrency = True
            else:
                print(f"note: {output.name} is built without concurrency: no Embedded runtime for "
                      f"{triple} or {alternative['triple']} (Scripts/fetch-embedded-linux.sh fetches one)")
        compiler = Compiler(toolchain, self.graph, self.product, triple, output / "objects",
                            cflags=cflags, cpu=config.get("cpu"),
                            defines=() if concurrency else NO_CONCURRENCY, module_paths=module_paths)
        objects = compiler.compile(self.targets, self.plugins)
        support += [CONCURRENCY_SUPPORT] if concurrency else []
        objects += compiler.compile_support(support)
        libraries = runtime_libraries(toolchain, triple, concurrency, output / "objects")
        sealed = seal_elf(toolchain, objects, libraries, output)
        if self.manifest is not None:
            manifest_file = output / "rt.manifest.json"
            manifest_file.write_bytes(self.manifest)
            run([toolchain.tool("llvm-objcopy"), "--add-section", f".rt_manifest={manifest_file}", sealed])
        problems = check_sealed(toolchain, sealed, macho=False, manifest=self.manifest,
                                file_format=config.get("file_format"))
        if config.get("no_altivec"):
            problems += altivec_problems(toolchain, sealed)
        if problems:
            raise BuildError(f"{output.name}:\n  " + "\n  ".join(problems))
        if not config.get("shared"):
            return archive(toolchain, sealed, output / "libapp.a")
        shared = link_shared(toolchain, sealed, output)
        problems = check_shared(toolchain, shared, manifest=self.manifest, file_format=config.get("file_format"))
        if problems:
            raise BuildError(f"{output.name}, {shared.name}:\n  " + "\n  ".join(problems))
        return shared

    def macho_slice(self, config, output):
        archives = []
        for slice_config in config["slices"]:
            directory = output / slice_config["arch"]
            concurrency = has_concurrency(self.toolchain, slice_config["triple"])
            compiler = Compiler(self.toolchain, self.graph, self.product, slice_config["triple"], directory / "objects",
                                cflags=slice_config.get("cflags", ()), features=slice_config.get("features", ()),
                                defines=() if concurrency else NO_CONCURRENCY)
            objects = compiler.compile(self.targets, self.plugins)
            support = [*slice_config.get("support", []), *([CONCURRENCY_SUPPORT] if concurrency else [])]
            objects += compiler.compile_support(support)
            libraries = runtime_libraries(self.toolchain, slice_config["triple"], concurrency, directory / "objects")
            sealed = seal_macho(self.toolchain, objects, libraries, directory,
                                dict(slice_config, manifest=self.manifest))
            problems = check_sealed(self.toolchain, sealed, macho=True, manifest=self.manifest)
            if problems:
                raise BuildError(f"{output.name} ({slice_config['arch']}):\n  " + "\n  ".join(problems))
            archives.append(archive(self.toolchain, sealed, directory / "libapp.a"))
        result = output / "libapp.a"
        if len(archives) == 1:
            shutil.copy(archives[0], result)
        else:
            run(["xcrun", "lipo", "-create", *archives, "-output", result])
        return result

    def contracts_section(self):
        """The rt.contracts records, read from a native ELF build of the product."""
        if self._contracts is None:
            directory = self.root / ".metadata"
            if directory.exists():
                shutil.rmtree(directory)
            # Any ELF triple works, as long as it has the Embedded
            # concurrency module: macOS toolchains ship it for
            # x86_64-unknown-none-elf, Linux toolchains only for their own
            # triple, and fetch-embedded-linux.sh copies arm64 Linux's.
            candidates = ["x86_64-unknown-none-elf", X86_64_LINUX["triple"], AARCH64_LINUX["triple"]]
            triple = next((t for t in candidates if has_concurrency(self.toolchain, t)), candidates[0])
            compiler = Compiler(self.toolchain, self.graph, self.product, triple, directory)
            objects = compiler.compile(self.targets, self.plugins)
            sealed = seal_elf(self.toolchain, objects, [], directory)
            self._contracts = dump_section(self.toolchain, sealed, ".rt_contracts")
        return self._contracts


# ---------------------------------------------------------------------------
# Bundle (§7.5)
# ---------------------------------------------------------------------------

SAFE_COMPONENT = re.compile(r"^[^/\x00]+$")


def safe_component(value, what):
    if not value or value in (".", "..") or not SAFE_COMPONENT.match(value):
        raise BuildError(f"{what} must be a single path component: {value!r}")
    return value


def code_resources(bundle):
    """Per-file SHA-256 hashes. Signing them is the packager's job."""
    files = {}
    for path in sorted(bundle.rglob("*")):
        relative = path.relative_to(bundle).as_posix()
        if path.is_file() and not relative.startswith("_CodeSignature/"):
            files[relative] = hashlib.sha256(path.read_bytes()).digest()
    return {"files": files}


def load_manifest(arguments):
    """Evaluates --manifest and applies the command-line overrides."""
    try:
        manifest = app_manifest.evaluate(arguments.manifest, Toolchain(Path(arguments.package)).tool("swiftc"))
    except app_manifest.ManifestError as error:
        raise BuildError(str(error))
    if getattr(arguments, "capability", None):
        raise BuildError("with --manifest, declare capabilities in the manifest")
    for field in ("id", "version", "build", "languages"):
        value = getattr(arguments, field, None)
        if value is not None:
            manifest[field] = value
    if getattr(arguments, "name", None):
        manifest["name"] = {"value": arguments.name}
    return manifest


def prepare_manifest(arguments, builder, targets, resources):
    """Checks the manifest and sets it on the builder. Returns the icon path."""
    manifest = arguments.loaded_manifest
    manifest_dir = Path(arguments.manifest).resolve().parent
    if getattr(arguments, "icon", None):
        icon = Path(arguments.icon).resolve()
        manifest["icon"] = icon.name
    else:
        icon = manifest_dir / manifest["icon"] if manifest.get("icon") else None
    contracts = decode_contracts(builder.contracts_section())
    errors, warnings = app_manifest.check(manifest, icon, resources, contracts, targets, TARGETS)
    for warning in warnings:
        print(f"warning: {warning}")
    if errors:
        raise BuildError("manifest:\n  " + "\n  ".join(errors))
    # Android's push configuration goes into the bundle as it is.
    arguments.google_services = None
    google_services = (manifest.get("android") or {}).get("googleServices")
    if google_services:
        arguments.google_services = manifest_dir / google_services
        if not arguments.google_services.is_file():
            raise BuildError(f"manifest:\n  android googleServices {google_services} not found")
    builder.manifest = app_manifest.encode(manifest)
    return icon


def manifest_resources(arguments):
    """--resources, or the resources directory next to the manifest."""
    if getattr(arguments, "resources", None):
        return Path(arguments.resources)
    if arguments.manifest:
        default = Path(arguments.manifest).resolve().parent / "resources"
        return default if default.is_dir() else None
    return None


def guest_product(arguments):
    product = arguments.product or (arguments.loaded_manifest or {}).get("product")
    if not product:
        raise BuildError("--product is required, unless the manifest names one")
    return product


def build_slices(arguments):
    arguments.loaded_manifest = load_manifest(arguments) if arguments.manifest else None
    builder = Builder(arguments.package, guest_product(arguments), arguments.dependency, arguments.plugin_path)
    targets = expand_targets(arguments.target)
    if arguments.loaded_manifest:
        prepare_manifest(arguments, builder, targets, manifest_resources(arguments))
    named = set(arguments.target)
    for target_id in targets:
        try:
            print(f"ok: {builder.slice(target_id)}")
        except ToolchainMissing as missing:
            if target_id in named:
                raise
            print(f"skipped {target_id}: {missing}")


SPRITES = "Sprites"

SCENES = "Scenes"

# What scene-convert reads, by extension (swift-scene's SceneFormats).
SCENE_MODELS = {".3dmf", ".3dm", ".obj", ".gltf", ".glb", ".dae", ".scn", ".usd", ".usda", ".usdc", ".usdz",
                ".ply", ".stl"}


def copy_resources(resources, destination, package):
    """Copies an app's resources into its bundle, baking its `Sprites` and
    `Scenes` folders with the package's tools (Packages/Games): a guest
    reads what's baked, which `SpriteAssets.load()` and
    `SceneAssets.load()` load, not the sources."""
    resources = Path(resources)
    baked = [name for name in (SPRITES, SCENES) if (resources / name).is_dir()]

    def skip_baked(directory, names):
        return baked if Path(directory).resolve() == resources.resolve() else []

    shutil.copytree(resources, destination, ignore=skip_baked)
    if SPRITES in baked:
        bake_sprites(resources / SPRITES, Path(destination) / SPRITES, package)
    if SCENES in baked:
        bake_scenes(resources / SCENES, Path(destination) / SCENES, package)


def bake_sprites(sprites, output, package):
    """Runs `sprite-bake`, which the package has as a product of its own or
    of Packages/Games, built for this machine."""
    run(["swift", "run", "--package-path", package, "sprite-bake", Path(sprites).resolve(), Path(output).resolve()],
        quiet=True, environment=HOST_ENVIRONMENT)
    print(f"baked {sprites}")


def bake_scenes(scenes, output, package):
    """Bakes each model at the top of a `Scenes` folder with swift-scene's
    `scene-convert --baked`, built for this machine: `ship.glb` becomes
    `ship.scene`, with its textures in `ship_textures/`. What the models
    refer to (a glTF's buffers, an OBJ's materials and textures) is read
    through them, not copied."""
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    models = sorted(path for path in Path(scenes).iterdir()
                    if path.is_file() and path.suffix.lower() in SCENE_MODELS)
    for model in models:
        run(["swift", "run", "--package-path", package, "scene-convert", "--baked", "--strict",
             model.resolve(), output / f"{model.stem}.scene"], quiet=True, environment=HOST_ENVIRONMENT)
        print(f"baked {model}")


def build_bundle(arguments):
    manifest = arguments.loaded_manifest = load_manifest(arguments) if arguments.manifest else None
    if manifest is None:
        for flag in ("id", "name", "version", "build"):
            if getattr(arguments, flag) is None:
                raise BuildError(f"--{flag} is required without --manifest")
    product = guest_product(arguments)
    builder = Builder(arguments.package, product, arguments.dependency, arguments.plugin_path)
    identifier = safe_component(manifest["id"] if manifest else arguments.id, "bundle identifier")
    executable = safe_component(arguments.executable or product, "executable name")
    resources = manifest_resources(arguments)
    if arguments.target:
        targets = expand_targets(arguments.target)
    elif manifest:
        targets = app_manifest.default_targets(manifest, TARGETS, PLATFORM_GROUPS)
    else:
        targets = expand_targets(["all"])
    if "wasm32" not in targets:
        targets.insert(0, "wasm32")  # every bundle carries App.wasm

    contracts = decode_contracts(builder.contracts_section())
    if manifest:
        icon = prepare_manifest(arguments, builder, targets, resources)
    else:
        icon = Path(arguments.icon) if arguments.icon else None
        capabilities = sorted(set(arguments.capability or []))
        required = sorted({c["capability"] for c in contracts if c["capability"]})
        missing = [c for c in required if c not in capabilities]
        if missing:
            raise BuildError(f"contracts require undeclared capabilities: {', '.join(missing)}")
        for unused in sorted(set(capabilities) - set(required) - app_manifest.optional_capabilities(contracts)):
            print(f"warning: capability '{unused}' is declared but no contract uses it")

    output = Path(arguments.output) if arguments.output else builder.root
    bundle = output / f"{identifier}.app"
    if bundle.exists():
        shutil.rmtree(bundle)
    bundle.mkdir(parents=True)

    named = set(arguments.target or [])
    for target_id in targets:
        try:
            built = builder.slice(target_id)
        except ToolchainMissing as missing:
            if target_id in named:
                raise
            print(f"skipped {target_id}: {missing}")
            continue
        destination = bundle / ("wasm32/App.wasm" if target_id == "wasm32" else f"lib/{target_id}/{built.name}")
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(built, destination)

    if resources:
        copy_resources(resources, bundle / "resources", builder.package)
    if icon:
        shutil.copy(icon, bundle / "icon.png")
    if getattr(arguments, "google_services", None):
        shutil.copy(arguments.google_services, bundle / app_manifest.GOOGLE_SERVICES)

    if manifest:
        app_manifest.write_strings_files(manifest, resources, bundle / "resources")
        info = app_manifest.info_plist(manifest, resources, "icon.png" if icon else None)
    else:
        info = {
            "CFBundleIdentifier": identifier,
            "CFBundleName": arguments.name,
            "CFBundleDisplayName": arguments.name,
            "CFBundleShortVersionString": arguments.version,
            "CFBundleVersion": str(arguments.build),
            "RTCapabilities": capabilities,
        }
        if arguments.languages:
            info["CFBundleLocalizations"] = arguments.languages
    info.update({
        "CFBundleExecutable": executable,
        "RTABIVersion": ABI_VERSION,
        "RTTargets": targets,
        "RTContracts": [{"Name": c["name"], "Version": c["version"], "Kind": c["kind"]} for c in contracts],
    })
    with open(bundle / "Info.plist", "wb") as file:
        plistlib.dump(info, file, sort_keys=True)

    signature = bundle / "_CodeSignature"
    signature.mkdir()
    with open(signature / "CodeResources", "wb") as file:
        plistlib.dump(code_resources(bundle), file)
    print(f"ok: {bundle}")
    return bundle


def expand_targets(names):
    targets = []
    for name in names:
        if name == "all":
            expanded = list(TARGETS)
        elif name in PLATFORM_GROUPS:
            expanded = PLATFORM_GROUPS[name]
        elif name in TARGETS:
            expanded = [name]
        else:
            raise BuildError(f"unknown target {name}; see `guest.py targets`")
        targets += [t for t in expanded if t not in targets]
    return targets


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)

    commands.add_parser("targets", help="list target IDs and platform groups")

    slice_parser = commands.add_parser("slice", help="build slices for targets or platform groups")
    slice_parser.add_argument("--package", default=".")
    slice_parser.add_argument("--product", help="guest library product; default the manifest's")
    slice_parser.add_argument("--target", action="append", required=True, help="target ID or group (repeatable)")
    slice_parser.add_argument("--manifest", help="App.swift: checked and embedded as rt.manifest")

    bundle_parser = commands.add_parser("bundle", help="build slices and assemble the universal bundle")
    bundle_parser.add_argument("--package", default=".")
    bundle_parser.add_argument("--manifest", help="App.swift; the flags below then override it")
    bundle_parser.add_argument("--product", help="guest library product; default the manifest's")
    bundle_parser.add_argument("--id", help="bundle identifier")
    bundle_parser.add_argument("--name")
    bundle_parser.add_argument("--version")
    bundle_parser.add_argument("--build", type=int, help="integer build number")
    bundle_parser.add_argument("--executable", help="CFBundleExecutable; defaults to the product")
    bundle_parser.add_argument("--target", action="append",
                               help="target ID or group; default the manifest's platforms, or all")
    bundle_parser.add_argument("--capability", action="append", help="declared capability (repeatable)")
    bundle_parser.add_argument("--language", dest="languages", action="append")
    bundle_parser.add_argument("--resources", help="directory copied to resources/; default the manifest's")
    bundle_parser.add_argument("--icon", help="PNG copied to icon.png")
    bundle_parser.add_argument("--output", help="directory for <id>.app")

    for subparser in (slice_parser, bundle_parser):
        subparser.add_argument("--dependency", action="append",
                               help="a dependency's checkout, [identity=]path (repeatable): read the package graph "
                                    "offline, from these, instead of resolving it with SwiftPM")
        subparser.add_argument("--plugin-path",
                               help="directory of the macro plugins, built as libraries, instead of building them")

    arguments = parser.parse_args()
    try:
        if arguments.command == "targets":
            for name, config in TARGETS.items():
                print(f"{name:22} {config['about']}")
            print()
            for group, names in PLATFORM_GROUPS.items():
                print(f"{group:22} {' '.join(names)}")
        elif arguments.command == "slice":
            build_slices(arguments)
        else:
            build_bundle(arguments)
    except BuildError as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
