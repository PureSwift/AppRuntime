#!/bin/bash
# Times swift-sprite's Physics2D benchmark module translated to C by wasm2c,
# compiled as Scripts/wasm2c-shim.py compiles a guest: wasm-rt with explicit
# bounds checks, stack depth counting and no guard pages, clang -O2. The
# module is swift-sprite's .build/benchmark/Physics2DBenchmark.wasm, from its
# Scripts/build-benchmark-wasm.sh.
#
#   Scripts/wasm2c-benchmark.sh <Physics2DBenchmark.wasm> [--scene name] [--repeats n] [--steps n]
#
# Needs WABT (wasm2c and its runtime sources; brew install wabt, or
# WABT_RUNTIME for the directory holding wasm-rt-impl.c) and clang.

set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -lt 1 ]; then
    echo "usage: $0 <Physics2DBenchmark.wasm> [--scene name] [--repeats n] [--steps n]" >&2
    exit 2
fi
wasm="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
shift

wasm2c="$(command -v wasm2c)" || { echo "error: wasm2c not found; install WABT" >&2; exit 1; }
prefix="$(cd "$(dirname "$(readlink -f "$wasm2c")")/.." && pwd)"
runtime="${WABT_RUNTIME:-}"
if [ -z "$runtime" ]; then
    for candidate in "$prefix/share/wabt/wasm2c" "$prefix/wasm2c" "$prefix/share/wabt"; do
        if [ -f "$candidate/wasm-rt-impl.c" ]; then
            runtime="$candidate"
            break
        fi
    done
fi
if [ -z "$runtime" ]; then
    echo "error: WABT's wasm-rt-impl.c not found; set WABT_RUNTIME" >&2
    exit 1
fi
# wasm-rt.h: in the prefix's include directory, or beside the runtime.
include="$runtime"
if [ -f "$prefix/include/wasm-rt.h" ]; then
    include="$prefix/include"
fi

out="$root/.build/wasm2c-benchmark"
mkdir -p "$out"
"$wasm2c" -n bench "$wasm" -o "$out/bench.c"

# wasm2c-shim.py's WASM_RT_DEFINES.
defines=(-DWASM_RT_MEMCHECK_GUARD_PAGES=0 -DWASM_RT_MEMCHECK_BOUNDS_CHECK=1 -DWASM_RT_STACK_DEPTH_COUNT=1
    -DWASM_RT_SKIP_SIGNAL_RECOVERY=1)
clang -O2 -w "${defines[@]}" -I "$out" -I "$runtime" -I "$include" \
    "$out/bench.c" "$runtime/wasm-rt-impl.c" "$runtime/wasm-rt-mem-impl.c" \
    "$root/Scripts/support/wasm2c-benchmark.c" -lm -o "$out/wasm2c-benchmark"

"$out/wasm2c-benchmark" "$@"
