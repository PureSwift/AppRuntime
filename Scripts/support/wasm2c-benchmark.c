/* Times swift-sprite's Physics2D benchmark module translated by wasm2c, as
 * swift-sprite's physics2d-benchmark times Physics2D natively: each scene as
 * Box2D's benchmark app runs it with one worker, steps 1..<n timed, and the
 * checksum the world ends in, which must equal the native one. Built and run
 * by Scripts/wasm2c-benchmark.sh, with wasm-rt as wasm2c-shim.py builds it
 * (explicit bounds checks, no guard pages).
 *
 *   wasm2c-benchmark [--scene name] [--repeats n] [--steps n]
 */

#include "bench.h"

#include <float.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* WASI preview 1: what Embedded Swift's libc imports, which a benchmark only
 * uses to write to stdout and stderr. */

struct w2c_wasi__snapshot__preview1 {
    w2c_bench *instance;
};

enum { WASI_SUCCESS = 0, WASI_BADF = 8, WASI_SPIPE = 70 };

static uint8_t *guest(struct w2c_wasi__snapshot__preview1 *wasi, uint32_t offset, uint64_t count) {
    wasm_rt_memory_t *memory = w2c_bench_memory(wasi->instance);
    if ((uint64_t)offset + count > memory->size) {
        wasm_rt_trap(WASM_RT_TRAP_OOB);
    }
    return memory->data + offset;
}

u32 w2c_wasi__snapshot__preview1_fd_write(struct w2c_wasi__snapshot__preview1 *wasi, u32 fd, u32 iovs, u32 count,
                                          u32 written) {
    if (fd != 1 && fd != 2) {
        return WASI_BADF;
    }
    uint32_t total = 0;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t vector[2];
        memcpy(vector, guest(wasi, iovs + 8 * i, 8), 8);
        fwrite(guest(wasi, vector[0], vector[1]), 1, vector[1], fd == 1 ? stdout : stderr);
        total += vector[1];
    }
    memcpy(guest(wasi, written, 4), &total, 4);
    return WASI_SUCCESS;
}

u32 w2c_wasi__snapshot__preview1_fd_close(struct w2c_wasi__snapshot__preview1 *wasi, u32 fd) {
    return WASI_BADF;
}

u32 w2c_wasi__snapshot__preview1_fd_seek(struct w2c_wasi__snapshot__preview1 *wasi, u32 fd, u64 offset, u32 whence,
                                         u32 result) {
    return fd <= 2 ? WASI_SPIPE : WASI_BADF;
}

/* fdstat: u8 filetype, u16 flags, u64 rights, u64 inherited rights. */
u32 w2c_wasi__snapshot__preview1_fd_fdstat_get(struct w2c_wasi__snapshot__preview1 *wasi, u32 fd, u32 stat) {
    if (fd > 2) {
        return WASI_BADF;
    }
    uint8_t value[24] = {0};
    value[0] = 2; /* character device */
    uint64_t rights = fd == 0 ? 2 /* fd_read */ : 64 /* fd_write */;
    memcpy(value + 8, &rights, 8);
    memcpy(guest(wasi, stat, 24), value, 24);
    return WASI_SUCCESS;
}

/* The benchmark. */

typedef struct Module {
    w2c_bench instance;
    struct w2c_wasi__snapshot__preview1 wasi;
} Module;

static Module *instantiate(void) {
    Module *module = calloc(1, sizeof(Module));
    module->wasi.instance = &module->instance;
    wasm2c_bench_instantiate(&module->instance, &module->wasi);
    w2c_bench_0x5Finitialize(&module->instance);
    return module;
}

static void destroy(Module *module) {
    wasm2c_bench_free(&module->instance);
    free(module);
}

static double now(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return time.tv_sec * 1000.0 + time.tv_nsec / 1e6;
}

static void usage(void) {
    fprintf(stderr, "usage: wasm2c-benchmark [--scene name] [--repeats n] [--steps n]\n");
    exit(2);
}

int main(int argc, char **argv) {
    const char *only = NULL;
    int repeats = 1;
    int steps = 0;
    for (int i = 1; i < argc; i += 2) {
        if (i + 1 >= argc) {
            usage();
        } else if (strcmp(argv[i], "--scene") == 0) {
            only = argv[i + 1];
        } else if (strcmp(argv[i], "--repeats") == 0) {
            repeats = atoi(argv[i + 1]) > 0 ? atoi(argv[i + 1]) : 1;
        } else if (strcmp(argv[i], "--steps") == 0) {
            steps = atoi(argv[i + 1]) > 0 ? atoi(argv[i + 1]) : 1;
        } else {
            usage();
        }
    }

    wasm_rt_init();
    printf("engine: wasm2c, clang -O2, bounds checks, minimum of %d runs\n\n", repeats);
    printf("%-16s%-8s%-14s%s\n", "scene", "steps", "ms", "checksum");

    int found = 0, deterministic = 1;
    Module *catalog = instantiate();
    uint32_t count = w2c_bench_bench_count(&catalog->instance);
    for (uint32_t scene = 0; scene < count; scene++) {
        char name[32] = {0};
        uint32_t pointer = w2c_bench_bench_name(&catalog->instance, scene);
        strncpy(name, (const char *)guest(&catalog->wasi, pointer, 1), sizeof(name) - 1);
        if (only != NULL && strcmp(only, name) != 0) {
            continue;
        }
        found = 1;
        uint32_t stepCount = steps > 0 ? (uint32_t)steps : w2c_bench_bench_steps(&catalog->instance, scene);
        double best = DBL_MAX;
        uint64_t checksum = 0;
        for (int run = 0; run < repeats; run++) {
            /* A fresh instance each run, as a fresh process is natively. */
            Module *module = instantiate();
            w2c_bench_bench_setup(&module->instance, scene);
            w2c_bench_bench_step(&module->instance, 0);
            double start = now();
            for (uint32_t step = 1; step < stepCount; step++) {
                w2c_bench_bench_step(&module->instance, step);
            }
            double ms = now() - start;
            uint64_t sum = w2c_bench_bench_checksum(&module->instance);
            w2c_bench_bench_teardown(&module->instance);
            destroy(module);
            if (run > 0 && sum != checksum) {
                deterministic = 0;
            }
            checksum = sum;
            best = ms < best ? ms : best;
        }
        printf("%-16s%-8u%-14.1f%016llx\n", name, stepCount, best, (unsigned long long)checksum);
        fflush(stdout);
    }
    destroy(catalog);
    wasm_rt_free();
    if (!found) {
        fprintf(stderr, "no scene named %s\n", only);
        return 2;
    }
    return deterministic ? 0 : 1;
}
