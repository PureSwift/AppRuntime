#!/bin/sh
# Draws an example on a real GL and checks the pixels: Mesa's software
# renderer in Docker, since a Mac has no OpenGL ES. The example is
# examples/ExampleGL, or with --product ExampleSprites or ExampleScene,
# Packages/Games' sprite game or 3D scene, whose baked sprites or ship the
# host reads from its bundle.
#
# It runs the example three times under Scripts/hosts/gl-mesa-host.c:
# - its Linux slice, libapp.so, which the host loads as a runner does;
# - its App.wasm as a Linux slice (wasm2c-shim.py slice), loaded the same
#   way;
# - its App.wasm translated by wasm2c, with the GL shim, compiled into the
#   host against the image's libc.
# All three must draw the same pixels. A host that doesn't export rt.h must
# fail to load libapp.so, naming a symbol it lacks. ExampleSprites' second
# frame must match Scripts/hosts/ExampleSprites-frame2.png, give or take a
# little rounding (Scripts/compare-frame.py), as ExampleScene's must match
# Scripts/hosts/ExampleScene-frame2.png; GL_MESA_UPDATE_REFERENCE=1
# writes it instead. It was drawn by Mesa 25.0.7's llvmpipe on arm64, in
# linuxappruntime-dev.
#
# Usage: Scripts/test-gl-mesa.sh [--product NAME] [--package DIR]
#            [--manifest FILE] [output-directory]
#
# --package and --manifest default to the product's: the repository for
# ExampleGL, whose slices are built with guest.py slice, and Packages/Games
# with its App.swift for ExampleSprites and ExampleScene, which are bundled
# with guest.py bundle so their resources are baked. The host has checks
# for those three.
#
# Needs Docker, and WABT for the wasm2c runs (brew install wabt). With
# $GL_MESA_TOOLS_IMAGE set, guest.py and wasm2c-shim.py run in that image
# instead, with the repository at /src: linuxappruntime-dev has Swift,
# wasm2c and clang, and needs the wasm Swift SDK from
# ~/Library/org.swift.swiftpm/swift-sdks, which is mounted for it. The
# package must then be in the repository.
#
# The image the host runs in is $GL_MESA_IMAGE, default ubuntu:24.04, and
# needs clang with Mesa's EGL and GLES2; they're installed with apt when
# missing. The frames are left in the output directory as frame1.ppm,
# frame2.ppm and, for ExampleSprites and ExampleScene, frame3.ppm.
#
# $GL_MESA_PLATFORM is the Docker platform, default the Docker host's own:
# linux/arm64, linux/amd64 or linux/arm/v7. Another architecture's runs
# under Docker's emulation, slowly.
#
# $GL_MESA_DRIVER is Mesa's software driver (GALLIUM_DRIVER), default
# Mesa's own choice, llvmpipe. linux/arm/v7 defaults to softpipe: under
# emulation llvmpipe's compiled code crashes there, whatever draws.
set -eu
scripts="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$scripts")"
image="${GL_MESA_IMAGE:-ubuntu:24.04}"
tools="${GL_MESA_TOOLS_IMAGE:-}"

product=ExampleGL package= manifest= output=
while [ $# -gt 0 ]; do
    case "$1" in
        --product) product="$2"; shift 2 ;;
        --package) package="$2"; shift 2 ;;
        --manifest) manifest="$2"; shift 2 ;;
        -*) echo "error: unknown option $1" >&2; exit 1 ;;
        *) output="$1"; shift ;;
    esac
done
case "$product" in
    ExampleGL) defines="" frames="frame1 frame2" ;;
    ExampleSprites)
        defines="-DHOST_SPRITES" frames="frame1 frame2 frame3"
        package="${package:-$root/Packages/Games}"
        manifest="${manifest:-$root/Packages/Games/Examples/ExampleSprites/App.swift}" ;;
    ExampleScene)
        defines="-DHOST_SCENE" frames="frame1 frame2 frame3"
        package="${package:-$root/Packages/Games}"
        manifest="${manifest:-$root/Packages/Games/Examples/ExampleScene/App.swift}" ;;
    *) echo "error: gl-mesa-host.c has no checks for $product" >&2; exit 1 ;;
esac
package="$(cd "${package:-$root}" && pwd)"
output="${output:-$root/.build/gl-mesa/$product}"

case "${GL_MESA_PLATFORM:-$(docker info --format '{{.Architecture}}')}" in
    aarch64|arm64|linux/arm64) platform=linux/arm64 target=linux-arm64 ;;
    x86_64|amd64|linux/amd64) platform=linux/amd64 target=linux-x86_64 ;;
    linux/arm/v7) platform=linux/arm/v7 target=linux-armv7 driver=softpipe ;;
    *) echo "error: no Linux slice for this platform" >&2; exit 1 ;;
esac
driver="${GL_MESA_DRIVER:-${driver:-}}"

rm -rf "$output"
mkdir -p "$output"
output="$(cd "$output" && pwd)" # Docker takes a relative path for a volume's name

# guest.py and wasm2c-shim.py, here or in the tools image. There the
# repository is at /src, as the image's other builds have it (a module cache
# remembers where it was made), and the output at /out.
tool() {
    if [ -n "$tools" ]; then
        script="$1"; shift
        set -- "$(inside "$script")" $(for argument; do inside "$argument"; done)
        docker run --rm -v "$root:/src" -v "$output:/out" \
            -v "$HOME/Library/org.swift.swiftpm/swift-sdks:/tmp/.swiftpm/swift-sdks:ro" -e HOME=/tmp \
            -w /src "$tools" python3 "$@"
    else
        python3 "$@"
    fi
}

# A path as the tools image sees it.
inside() {
    case "$1" in
        "$output"|"$output"/*) echo "/out${1#"$output"}" ;;
        "$root"|"$root"/*) echo "/src${1#"$root"}" ;;
        *) echo "$1" ;;
    esac
}

if [ -n "$manifest" ]; then
    # A bundle: its slices, and its resources with the sprites baked.
    tool "$scripts/guest.py" bundle --package "$package" --manifest "$(cd "$(dirname "$manifest")" && pwd)/$(basename "$manifest")" \
        --target wasm32 --target "$target" --output "$output/bundle"
    app="$(ls -d "$output"/bundle/*.app)"
    wasm="$app/wasm32/App.wasm" slice="$app/lib/$target/libapp.so"
    cp -R "$app/resources" "$output/resources"
else
    tool "$scripts/guest.py" slice --product "$product" --package "$package" --target wasm --target "$target"
    wasm="$package/.build/guest/$product/wasm32/App.wasm" slice="$package/.build/guest/$product/$target/libapp.so"
    mkdir -p "$output/resources"
fi
tool "$scripts/wasm2c-shim.py" sources --wasm "$wasm" --output "$output/wasm2c"
tool "$scripts/wasm2c-shim.py" slice --wasm "$wasm" --output "$output/wasm2c-slice" --target "$target"
cp "$output/wasm2c-slice/$target/libapp.so" "$output/libapp-wasm2c.so"
cp "$slice" "$scripts/hosts/gl-mesa-host.c" "$root/Sources/CRuntime/include/rt.h" "$output/"

# The platform is named: a tag last pulled for another one is otherwise run.
docker run --rm --platform "$platform" -v "$output":/work -w /work -e LIBGL_ALWAYS_SOFTWARE=1 \
    -e APP_RESOURCES=/work/resources -e DEFINES="$defines" -e FRAMES="$frames" \
    ${driver:+-e GALLIUM_DRIVER="$driver"} "$image" sh -euc '
    if ! command -v clang >/dev/null || [ ! -e /usr/include/GLES2/gl2.h ]; then
        apt-get update -qq >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq clang libegl1-mesa-dev libgles2-mesa-dev libgl1-mesa-dri >/dev/null
    fi
    named() { for frame in $FRAMES; do printf "%s " "$frame$1.ppm"; done; }
    same() { for frame in $FRAMES; do cmp "$frame.ppm" "$frame$1.ppm"; done; }
    echo "==> native slice: libapp.so, loaded"
    clang -O1 -w -I. $DEFINES -DHOST_LOADS -DHOST_GENERATION -rdynamic gl-mesa-host.c -lEGL -lGLESv2 -lm -ldl -o host-loads
    ./host-loads ./libapp.so $(named "")
    clang -O1 -w -I. $DEFINES -DHOST_LOADS gl-mesa-host.c -lEGL -lGLESv2 -lm -ldl -o host-exports-nothing
    if ./host-exports-nothing ./libapp.so >refused.txt 2>&1; then
        echo "FAIL libapp.so loaded into a host without rt.h"; exit 1
    fi
    grep -q "undefined symbol: rt_" refused.txt
    echo "ok: a host without rt.h is refused: $(cat refused.txt)"
    echo "==> wasm2c slice: libapp.so, loaded"
    ./host-loads ./libapp-wasm2c.so $(named -wasm2c-slice)
    same -wasm2c-slice
    echo "==> wasm2c, compiled in"
    cd wasm2c
    clang -O1 -w $(sed "s/^/-D/" defines.txt) $DEFINES -DHOST_GENERATION -I. ../gl-mesa-host.c $(cat sources.txt) -lEGL -lGLESv2 -lm -o ../host-wasm2c
    cd ..
    ./host-wasm2c $(named -wasm2c)
    same -wasm2c
    echo "ok: all three draw the same pixels"
'

case "$product" in
    ExampleSprites|ExampleScene)
        python3 "$scripts/compare-frame.py" "$output/frame2.ppm" "$scripts/hosts/$product-frame2.png" \
            ${GL_MESA_UPDATE_REFERENCE:+--update} ;;
esac
