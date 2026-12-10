/*
 * gl-mesa-host.c: a minimal C host that draws an example app on a real GL
 * and looks at the pixels: examples/ExampleGL, or with HOST_SPRITES,
 * Packages/Games' ExampleSprites. Scripts/test-gl-mesa.sh builds and runs it
 * in Docker, with Mesa's software renderer, against the example's Linux
 * slice, which it loads, and against its App.wasm translated by wasm2c,
 * which is compiled in.
 *
 * It has just enough of rt.h for the app to start: classes and methods get
 * numbers, constructors return handles, strings, bytes and lists hold what
 * they're given, and it remembers the delegate the app gives `Surface.make`.
 * The `Files` contract reads the bundle directory from the folder in
 * $APP_RESOURCES (default ./resources) and answers at once; `FontFace` has
 * no faces, so text isn't drawn. Then it makes an EGL pbuffer context and
 * calls the delegate's `resize` and `frame` through rt_dispatch, as a host
 * does.
 *
 * ExampleGL: the triangle points up at angle 0 and turns one radian a
 * second, so pi seconds later it points down. A context is then destroyed
 * and made again, and the app must draw in the new one.
 *
 * ExampleSprites (HOST_SPRITES): the game's first frame, and the frame two
 * seconds on at 30 frames a second, after the first rock has hit the ship.
 * Its sprites must be on screen, and after a new context, drawn again.
 *
 * HOST_GENERATION: defines rt_gl_context_generation, which a wasm2c slice
 * that draws asks of its host (gl_shim.h), whether it's compiled in or a
 * libapp.so made from App.wasm.
 *
 * HOST_LOADS: the app isn't linked in. The host loads a Linux slice, the
 * libapp.so given as its first argument, as a runner does (DynamicRuntime.md
 * §7.6): the library names no other, and binds rt.h and GL to what this
 * process has. Build it with -rdynamic, so the process exports the rt.h it
 * defines.
 *
 * Usage: gl-mesa-host [libapp.so] [frame1.ppm [frame2.ppm [frame3.ppm]]]
 * (frame3, after a new context: HOST_SPRITES only)
 */
#include <dirent.h>
#include <sys/stat.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "rt.h"

#ifdef HOST_LOADS
#include <dlfcn.h>
static rt_status (*app_main)(void);
static rt_status (*app_dispatch)(uint32_t context, uint32_t index, rt_obj self,
                                 const rt_slot *args, uint32_t nargs, rt_slot *ret, uint32_t nret);
#define rt_main app_main
#define rt_dispatch app_dispatch
#endif

#if defined(HOST_SPRITES) || defined(HOST_SCENE)
#define WIDTH 320
#define HEIGHT 480
#else
#define WIDTH 256
#define HEIGHT 256
#endif
#define MAX 256

static char class_names[MAX][96];
static uint32_t class_count = 1;
static struct { uint32_t cls; char key[96]; } methods[MAX];
static uint32_t method_count = 1;
static uint32_t next_handle = 100;

/* Every handle the host makes: what a string, bytes or list holds. */
enum { OBJECT_OTHER, OBJECT_STRING, OBJECT_BYTES, OBJECT_LIST };
typedef struct {
    int kind, references;
    unsigned char *data;
    size_t length;
    rt_obj *items;
    uint32_t count;
} object;
static object *objects;
static uint32_t object_capacity;

static rt_obj new_object(int kind) {
    rt_obj handle = next_handle++;
    if (handle >= object_capacity) {
        uint32_t capacity = object_capacity ? object_capacity * 2 : 1024;
        while (capacity <= handle) capacity *= 2;
        objects = realloc(objects, capacity * sizeof(object));
        memset(objects + object_capacity, 0, (capacity - object_capacity) * sizeof(object));
        object_capacity = capacity;
    }
    objects[handle] = (object){ .kind = kind, .references = 1 };
    return handle;
}

static object *find(rt_obj handle) {
    return handle < object_capacity ? &objects[handle] : NULL;
}

static rt_obj new_data(int kind, const void *data, size_t length) {
    rt_obj handle = new_object(kind);
    objects[handle].data = malloc(length ? length : 1);
    if (length) memcpy(objects[handle].data, data, length);
    objects[handle].length = length;
    return handle;
}

/* The classes the host answers for. */
static uint32_t list_class, files_class, font_class;

static uint32_t surface_class, surface_object, surface_delegate;
static uint32_t delegate_context, frame_index = ~0u, resize_index = ~0u, lost_index = ~0u, restored_index = ~0u;
static struct { uint32_t handle, context, did_list, did_read, did_fail; } exported[MAX * 16];
static uint32_t exported_count;

#ifdef HOST_GENERATION
static uint32_t generation;
uint32_t rt_gl_context_generation(void) { return generation; }
#endif

rt_class_id rt_class(const char *name, size_t len) {
    for (uint32_t i = 1; i < class_count; i++)
        if (strlen(class_names[i]) == len && memcmp(class_names[i], name, len) == 0) return i;
    snprintf(class_names[class_count], sizeof class_names[0], "%.*s", (int)len, name);
    if (strcmp(class_names[class_count], "org.pureswift.graphics.Surface") == 0) surface_class = class_count;
    if (strcmp(class_names[class_count], "org.pureswift.runtime.List") == 0) list_class = class_count;
    if (strcmp(class_names[class_count], "org.pureswift.files.Files") == 0) files_class = class_count;
    if (strcmp(class_names[class_count], "org.pureswift.fonts.FontFace") == 0) font_class = class_count;
    printf("host: class %s\n", class_names[class_count]);
    return class_count++;
}

rt_method_id rt_method(rt_class_id cls, const char *name, size_t name_len, const char *sig, size_t sig_len, uint32_t flags) {
    methods[method_count].cls = cls;
    snprintf(methods[method_count].key, sizeof methods[0].key, "%.*s", (int)name_len, name);
    return method_count++;
}

/* The exported object's context and method, for a name it implements. */
static int callback(rt_obj target, int which, uint32_t *context, uint32_t *index) {
    for (uint32_t i = 0; i < exported_count; i++) {
        if (exported[i].handle != target) continue;
        uint32_t found = which == 0 ? exported[i].did_list : which == 1 ? exported[i].did_read : exported[i].did_fail;
        if (found == ~0u) return 0;
        *context = exported[i].context;
        *index = found;
        return 1;
    }
    return 0;
}

static void answer_failure(rt_obj target, int32_t error) {
    uint32_t context, index;
    if (!callback(target, 2, &context, &index)) return;
    rt_slot args[1] = { (rt_slot)(uint32_t)error };
    rt_dispatch(context, index, target, args, 1, NULL, 0);
}

/* A path in the bundle, under $APP_RESOURCES. Other directories have
 * nothing, and a path may not climb out. */
static int resource_path(rt_slot directory, rt_obj path, char *buffer, size_t capacity) {
    object *string = find(path);
    if ((int32_t)directory != 4 || !string || string->kind != OBJECT_STRING) return 0;
    if (string->length >= 2 && memmem(string->data, string->length, "..", 2)) return 0;
    const char *root = getenv("APP_RESOURCES");
    snprintf(buffer, capacity, "%s/%.*s", root ? root : "resources", (int)string->length, string->data);
    return 1;
}

/* Files' list:path:callback: and read:path:offset:length:callback:,
 * answered before they return. */
static void files(const char *key, const rt_slot *args, uint32_t nargs) {
    char path[1024];
    if (strncmp(key, "list:", 5) == 0 && nargs >= 3) {
        rt_obj target = (rt_obj)args[2];
        DIR *directory = resource_path(args[0], (rt_obj)args[1], path, sizeof path) ? opendir(path) : NULL;
        uint32_t context, index;
        if (!directory || !callback(target, 0, &context, &index)) {
            if (directory) closedir(directory);
            answer_failure(target, 2);
            return;
        }
        rt_obj list = new_object(OBJECT_LIST);
        struct dirent *entry;
        while ((entry = readdir(directory))) {
            if (entry->d_name[0] == '.') continue;
            char name[512], full[1600];
            struct stat status;
            snprintf(full, sizeof full, "%s/%s", path, entry->d_name);
            int folder = stat(full, &status) == 0 && S_ISDIR(status.st_mode);
            snprintf(name, sizeof name, "%s%s", entry->d_name, folder ? "/" : "");
            object *items = &objects[list];
            items->items = realloc(items->items, (items->count + 1) * sizeof(rt_obj));
            items->items[items->count++] = new_data(OBJECT_STRING, name, strlen(name));
        }
        closedir(directory);
        rt_slot answer[1] = { list };
        rt_dispatch(context, index, target, answer, 1, NULL, 0);
        rt_release(list);
    } else if (strncmp(key, "read:", 5) == 0 && nargs >= 5) {
        rt_obj target = (rt_obj)args[4];
        int64_t offset = (int64_t)args[2], length = (int64_t)args[3];
        FILE *file = resource_path(args[0], (rt_obj)args[1], path, sizeof path) ? fopen(path, "rb") : NULL;
        uint32_t context, index;
        if (!file || !callback(target, 1, &context, &index)) {
            if (file) fclose(file);
            answer_failure(target, 2);
            return;
        }
        fseek(file, 0, SEEK_END);
        long size = ftell(file);
        if (offset > size) offset = size;
        if (length < 0 || offset + length > size) length = size - offset;
        unsigned char *data = malloc(length ? length : 1);
        fseek(file, offset, SEEK_SET);
        length = (int64_t)fread(data, 1, length, file);
        fclose(file);
        rt_obj bytes = new_data(OBJECT_BYTES, data, length);
        free(data);
        rt_slot answer[1] = { bytes };
        rt_dispatch(context, index, target, answer, 1, NULL, 0);
        rt_release(bytes);
    } else if (nargs > 0) {
        /* Writes and the rest: nothing here is writable. */
        answer_failure((rt_obj)args[nargs - 1], 1);
    }
}

rt_status rt_call(rt_obj target, rt_method_id method, const rt_slot *args, uint32_t nargs, rt_slot *ret, uint32_t nret) {
    const char *key = methods[method].key;
    uint32_t cls = methods[method].cls;
    for (uint32_t i = 0; i < nret; i++) ret[i] = 0;
    if (cls && cls == list_class) {
        object *list = find(target);
        if (strcmp(key, "make") == 0 && nret > 0) {
            ret[0] = new_object(OBJECT_LIST);
        } else if (list && strcmp(key, "count") == 0 && nret > 0) {
            ret[0] = list->count;
        } else if (list && strcmp(key, "objectAt:") == 0 && nret > 0 && nargs > 0 && (uint32_t)args[0] < list->count) {
            ret[0] = list->items[(uint32_t)args[0]];
            rt_retain((rt_obj)ret[0]);
        } else if (list && strcmp(key, "append:") == 0 && nargs > 0) {
            /* The list takes the reference it's given. */
            list->items = realloc(list->items, (list->count + 1) * sizeof(rt_obj));
            list->items[list->count++] = (rt_obj)args[0];
        }
    } else if (cls && cls == font_class) {
        /* No faces: Typeface.system is nil, and labels have no font. */
    } else if (cls && cls == files_class && strcmp(key, "shared") == 0 && nret > 0) {
        ret[0] = new_object(OBJECT_OTHER);
    } else if (cls && cls == files_class) {
        files(key, args, nargs);
    } else if (strncmp(key, "make", 4) == 0 && nret > 0) {
        ret[0] = new_object(OBJECT_OTHER);
        if (cls == surface_class) {
            surface_object = (uint32_t)ret[0];
            surface_delegate = (uint32_t)args[0];
        }
    } else if (strcmp(key, "identifier") == 0 && nret > 0) {
        ret[0] = 42;
    }
    return RT_OK;
}

void rt_retain(rt_obj obj) {
    object *found = find(obj);
    if (found && found->references > 0) found->references++;
}

void rt_release(rt_obj obj) {
    object *found = find(obj);
    if (!found || found->references <= 0 || --found->references > 0) return;
    for (uint32_t i = 0; i < found->count; i++) rt_release(found->items[i]);
    free(found->data);
    free(found->items);
    *found = (object){ 0 };
}

int32_t rt_same(rt_obj a, rt_obj b) { return a == b; }
int32_t rt_is_instance(rt_obj obj, rt_class_id cls) { return 0; }
rt_obj rt_string_new(const char *utf8, size_t len) { return new_data(OBJECT_STRING, utf8, len); }

static size_t read_data(rt_obj handle, int kind, void *buf, size_t cap) {
    object *found = find(handle);
    if (!found || found->kind != kind) return 0;
    if (buf && cap) memcpy(buf, found->data, found->length < cap ? found->length : cap);
    return found->length;
}

size_t rt_string_utf8(rt_obj str, char *buf, size_t cap) { return read_data(str, OBJECT_STRING, buf, cap); }
rt_obj rt_bytes_new(const void *ptr, size_t len) { return new_data(OBJECT_BYTES, ptr, len); }
size_t rt_bytes_read(rt_obj bytes, void *buf, size_t cap) { return read_data(bytes, OBJECT_BYTES, buf, cap); }
size_t rt_error_message(char *buf, size_t cap) { return 0; }

static int named(const rt_method_decl *decl, const char *name) {
    size_t length = strlen(name);
    return decl->name_len == length && memcmp(decl->name, name, length) == 0;
}

rt_obj rt_implement(const rt_class_id *interfaces, uint32_t ninterfaces, const rt_method_decl *decls, uint32_t ndecls, uint32_t context) {
    rt_obj handle = new_object(OBJECT_OTHER);
    uint32_t slot = exported_count < MAX * 16 ? exported_count++ : MAX * 16 - 1;
    exported[slot].handle = handle;
    exported[slot].context = context;
    exported[slot].did_list = exported[slot].did_read = exported[slot].did_fail = ~0u;
    for (uint32_t i = 0; i < ndecls; i++) {
        if (decls[i].name_len >= 16 && memcmp(decls[i].name, "frame:timestamp:", 16) == 0) { frame_index = i; delegate_context = context; }
        if (decls[i].name_len >= 13 && memcmp(decls[i].name, "resize:width:", 13) == 0) resize_index = i;
        if (named(&decls[i], "contextLost:")) lost_index = i;
        if (named(&decls[i], "contextRestored:")) restored_index = i;
        if (named(&decls[i], "didList:")) exported[slot].did_list = i;
        if (named(&decls[i], "didRead:")) exported[slot].did_read = i;
        if (named(&decls[i], "didFail:")) exported[slot].did_fail = i;
    }
    return handle;
}

static rt_slot float_slot(float value) { uint32_t bits; memcpy(&bits, &value, 4); return bits; }

static void frame(int64_t timestamp) {
    rt_slot args[4] = { surface_object, (rt_slot)timestamp, WIDTH, HEIGHT };
    rt_status status = rt_dispatch(delegate_context, frame_index, surface_delegate, args, 4, NULL, 0);
    if (status != RT_OK) { printf("FAIL frame returned %d\n", (int)status); exit(1); }
    glFinish();
}

static void pixel(int x, int y, unsigned char rgba[4]) {
    glReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, rgba);
}

static int is_background(const unsigned char p[4]) {
    return abs(p[0] - 20) <= 2 && abs(p[1] - 20) <= 2 && abs(p[2] - 26) <= 2;
}

static unsigned char image[WIDTH * HEIGHT * 4];

static void save(const char *path) {
    glReadPixels(0, 0, WIDTH, HEIGHT, GL_RGBA, GL_UNSIGNED_BYTE, image);
    FILE *file = fopen(path, "wb");
    if (!file) return;
    fprintf(file, "P6\n%d %d\n255\n", WIDTH, HEIGHT);
    for (int y = HEIGHT - 1; y >= 0; y--)
        for (int x = 0; x < WIDTH; x++) fwrite(image + (y * WIDTH + x) * 4, 1, 3, file);
    fclose(file);
}

#ifdef HOST_SPRITES
/* How many pixels of the frame are near a color. */
static int count_near(int r, int g, int b, int tolerance) {
    glReadPixels(0, 0, WIDTH, HEIGHT, GL_RGBA, GL_UNSIGNED_BYTE, image);
    int count = 0;
    for (int i = 0; i < WIDTH * HEIGHT; i++) {
        const unsigned char *p = image + i * 4;
        if (abs(p[0] - r) <= tolerance && abs(p[1] - g) <= tolerance && abs(p[2] - b) <= tolerance) count++;
    }
    return count;
}

/* Pixels of rock: brown, red above green above blue. */
static int count_rock(void) {
    glReadPixels(0, 0, WIDTH, HEIGHT, GL_RGBA, GL_UNSIGNED_BYTE, image);
    int count = 0;
    for (int i = 0; i < WIDTH * HEIGHT; i++) {
        const unsigned char *p = image + i * 4;
        if (p[0] >= 60 && p[0] > p[1] && p[1] > p[2] && p[0] - p[2] >= 25) count++;
    }
    return count;
}

/* The ship's blue, the map's stars and the rocks, each as many pixels as a
 * frame of the game should have, with the clear color behind them. */
static int ship_pixels(void) { return count_near(120, 200, 255, 3); }
static int star_pixels(void) { return count_near(220, 220, 255, 3); }

/* Frames from `*timestamp` on, 1/30 s apart. */
static void frames(int64_t *timestamp, int count) {
    for (int i = 0; i < count; i++) {
        frame(*timestamp);
        *timestamp += 33333333LL;
    }
}
#endif

#ifdef HOST_SCENE
/* What a frame of the 3D scene shows, by pixel: the clear color and the
 * floor's grey (both as the renderer writes them, in sRGB), and the lit
 * crates and ship, warm (red above blue) or blue. */
typedef struct { int clear, floor, warm, blue; } scene_pixels;

static int near(const unsigned char *p, int r, int g, int b, int tolerance) {
    return abs(p[0] - r) <= tolerance && abs(p[1] - g) <= tolerance && abs(p[2] - b) <= tolerance;
}

static scene_pixels count_scene(void) {
    glReadPixels(0, 0, WIDTH, HEIGHT, GL_RGBA, GL_UNSIGNED_BYTE, image);
    scene_pixels counts = { 0, 0, 0, 0 };
    for (int i = 0; i < WIDTH * HEIGHT; i++) {
        const unsigned char *p = image + i * 4;
        if (near(p, 59, 65, 85, 4)) counts.clear++;
        else if (near(p, 156, 160, 169, 6)) counts.floor++;
        else if (p[0] > p[1] && p[0] - p[2] >= 25) counts.warm++;
        else if (p[2] - p[0] >= 25) counts.blue++;
    }
    return counts;
}

static void frames(int64_t *timestamp, int count) {
    for (int i = 0; i < count; i++) {
        frame(*timestamp);
        *timestamp += 33333333LL;
    }
}

static unsigned char first_frame[WIDTH * HEIGHT * 4];
#endif

#define CHECK(condition) if (!(condition)) { printf("FAIL %s\n", #condition); failures++; }

int main(int argc, char **argv) {
    int failures = 0;
#ifdef HOST_LOADS
    if (argc < 2) { printf("FAIL no libapp.so given\n"); return 1; }
    /* RTLD_LAZY: the library itself asks to bind everything now (-z now). */
    void *app = dlopen(argv[1], RTLD_LAZY | RTLD_LOCAL);
    if (!app) { printf("FAIL %s\n", dlerror()); return 1; }
    app_main = dlsym(app, "rt_main");
    app_dispatch = dlsym(app, "rt_dispatch");
    if (!app_main || !app_dispatch || !dlsym(app, "rt_finalize")) { printf("FAIL %s\n", dlerror()); return 1; }
    printf("host: loaded %s\n", argv[1]);
    argv++, argc--;
#endif
    EGLDisplay display = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, NULL);
    EGLint major, minor;
    if (display == EGL_NO_DISPLAY || !eglInitialize(display, &major, &minor)) { printf("FAIL no EGL display (0x%x)\n", eglGetError()); return 1; }
    const EGLint config_attributes[] = { EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
                                         EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE };
    EGLConfig config; EGLint count;
    if (!eglChooseConfig(display, config_attributes, &config, 1, &count) || count < 1) { printf("FAIL no EGL config\n"); return 1; }
    const EGLint surface_attributes[] = { EGL_WIDTH, WIDTH, EGL_HEIGHT, HEIGHT, EGL_NONE };
    EGLSurface surface = eglCreatePbufferSurface(display, config, surface_attributes);
    const EGLint context_attributes[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    eglBindAPI(EGL_OPENGL_ES_API);
    EGLContext context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
    if (surface == EGL_NO_SURFACE || context == EGL_NO_CONTEXT || !eglMakeCurrent(display, surface, surface, context)) {
        printf("FAIL no GL context (0x%x)\n", eglGetError()); return 1;
    }
    printf("host: %s | %s | %s\n", glGetString(GL_VERSION), glGetString(GL_RENDERER), glGetString(GL_SHADING_LANGUAGE_VERSION));

    rt_status status = rt_main();
    printf("host: rt_main returned %d; surface %u, delegate %u, frame index %u\n", (int)status, surface_object, surface_delegate, frame_index);
    CHECK(status == RT_OK);
    CHECK(surface_object != 0 && frame_index != ~0u && resize_index != ~0u);
    if (failures) return 1;

    rt_slot resize_args[4] = { surface_object, WIDTH, HEIGHT, float_slot(1.0f) };
    CHECK(rt_dispatch(delegate_context, resize_index, surface_delegate, resize_args, 4, NULL, 0) == RT_OK);

#ifdef HOST_SPRITES
    /* The first frame: the map's stars and the ship, at the bottom in the
     * middle; the first rock is still above the view. */
    int64_t timestamp = 1000000000LL;
    frames(&timestamp, 1);
    CHECK(glGetError() == GL_NO_ERROR);
    int clear = count_near(12, 14, 30, 3), ship = ship_pixels(), stars = star_pixels(), rock = count_rock();
    printf("host: frame 1: clear %d, ship %d, stars %d, rock %d\n", clear, ship, stars, rock);
    CHECK(clear > WIDTH * HEIGHT * 9 / 10);
    CHECK(ship >= 150);
    CHECK(stars >= 300);
    CHECK(rock == 0);
    unsigned char middle[4];
    pixel(WIDTH / 2, 60, middle);
    CHECK(middle[2] == 255 && middle[1] > middle[0]);
    if (argc > 1) save(argv[1]);

    /* Two seconds on: the first rock has hit the ship and gone, and the
     * next ones fall elsewhere. */
    frames(&timestamp, 60);
    CHECK(glGetError() == GL_NO_ERROR);
    ship = ship_pixels(); stars = star_pixels(); rock = count_rock();
    printf("host: frame 2: ship %d, stars %d, rock %d\n", ship, stars, rock);
    CHECK(ship >= 150);
    CHECK(rock >= 100);
    int near_ship = 0;
    for (int y = 40; y < 100; y++)
        for (int x = WIDTH / 2 - 30; x < WIDTH / 2 + 30; x++) {
            const unsigned char *p = image + (y * WIDTH + x) * 4;
            if (p[0] >= 60 && p[0] > p[1] && p[1] > p[2] && p[0] - p[2] >= 25) near_ship++;
        }
    CHECK(near_ship == 0);
    if (argc > 2) save(argv[2]);

    /* A lost context: a new one, and the game uploads its textures again. */
    if (lost_index != ~0u && restored_index != ~0u) {
        rt_slot only[1] = { surface_object };
        CHECK(rt_dispatch(delegate_context, lost_index, surface_delegate, only, 1, NULL, 0) == RT_OK);
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroyContext(display, context);
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
        CHECK(eglMakeCurrent(display, surface, surface, context));
#ifdef HOST_GENERATION
        generation++;
#endif
        CHECK(rt_dispatch(delegate_context, restored_index, surface_delegate, only, 1, NULL, 0) == RT_OK);
        frames(&timestamp, 1);
        CHECK(glGetError() == GL_NO_ERROR);
        ship = ship_pixels(); stars = star_pixels(); rock = count_rock();
        printf("host: after a new context: ship %d, stars %d, rock %d\n", ship, stars, rock);
        CHECK(ship >= 150);
        CHECK(stars >= 300);
        CHECK(rock >= 100);
        if (argc > 3) save(argv[3]);
    }
#elif defined(HOST_SCENE)
    /* The first frame: the ship over the floor, in its ring of crates. */
    int64_t timestamp = 1000000000LL;
    frames(&timestamp, 1);
    CHECK(glGetError() == GL_NO_ERROR);
    scene_pixels seen = count_scene();
    printf("host: frame 1: clear %d, floor %d, warm %d, blue %d\n", seen.clear, seen.floor, seen.warm, seen.blue);
    CHECK(seen.clear >= WIDTH * HEIGHT / 4);
    CHECK(seen.floor >= WIDTH * HEIGHT / 4);
    CHECK(seen.warm >= 1000);
    CHECK(seen.blue >= 3000);
    memcpy(first_frame, image, sizeof image);
    if (argc > 1) save(argv[1]);

    /* A second on, the ship has turned: some pixels change. */
    frames(&timestamp, 30);
    CHECK(glGetError() == GL_NO_ERROR);
    seen = count_scene();
    int changed = 0;
    for (int i = 0; i < WIDTH * HEIGHT * 4; i += 4)
        if (memcmp(image + i, first_frame + i, 3) != 0) changed++;
    printf("host: frame 2: changed %d, floor %d, warm %d, blue %d\n", changed, seen.floor, seen.warm, seen.blue);
    CHECK(changed >= 500);
    CHECK(seen.blue >= 3000);
    if (argc > 2) save(argv[2]);

    /* A lost context: the program and the ship's texture are made again. */
    if (lost_index != ~0u && restored_index != ~0u) {
        rt_slot only[1] = { surface_object };
        CHECK(rt_dispatch(delegate_context, lost_index, surface_delegate, only, 1, NULL, 0) == RT_OK);
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroyContext(display, context);
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
        CHECK(eglMakeCurrent(display, surface, surface, context));
#ifdef HOST_GENERATION
        generation++;
#endif
        CHECK(rt_dispatch(delegate_context, restored_index, surface_delegate, only, 1, NULL, 0) == RT_OK);
        frames(&timestamp, 1);
        CHECK(glGetError() == GL_NO_ERROR);
        seen = count_scene();
        printf("host: after a new context: floor %d, warm %d, blue %d\n", seen.floor, seen.warm, seen.blue);
        CHECK(seen.floor >= WIDTH * HEIGHT / 4);
        CHECK(seen.warm >= 1000);
        CHECK(seen.blue >= 3000);
        if (argc > 3) save(argv[3]);
    }
#else
    unsigned char corner[4], middle[4], upper[4], lower[4];
    /* Frame 1: angle 0. The triangle points up: (0, 0.6) is inside it, (0, -0.6) below it. */
    frame(1000000000LL);
    CHECK(glGetError() == GL_NO_ERROR);
    pixel(2, 2, corner); pixel(WIDTH / 2, WIDTH / 2, middle);
    pixel(WIDTH / 2, (int)(WIDTH * 0.8), upper); pixel(WIDTH / 2, (int)(WIDTH * 0.2), lower);
    printf("host: frame 1: corner %d,%d,%d middle %d,%d,%d upper %d,%d,%d lower %d,%d,%d\n", corner[0], corner[1], corner[2],
           middle[0], middle[1], middle[2], upper[0], upper[1], upper[2], lower[0], lower[1], lower[2]);
    CHECK(is_background(corner));
    CHECK(!is_background(middle));
    CHECK(!is_background(upper) && upper[0] > upper[1] && upper[0] > upper[2]); /* near the red corner */
    CHECK(is_background(lower));
    if (argc > 1) save(argv[1]);

    /* Frame 2: pi seconds later, half a turn. The triangle points down. */
    frame(1000000000LL + 3141592654LL);
    pixel(WIDTH / 2, (int)(WIDTH * 0.8), upper); pixel(WIDTH / 2, (int)(WIDTH * 0.2), lower); pixel(WIDTH / 2, WIDTH / 2, middle);
    printf("host: frame 2: middle %d,%d,%d upper %d,%d,%d lower %d,%d,%d\n",
           middle[0], middle[1], middle[2], upper[0], upper[1], upper[2], lower[0], lower[1], lower[2]);
    CHECK(is_background(upper));
    CHECK(!is_background(lower) && lower[0] > lower[1] && lower[0] > lower[2]);
    CHECK(!is_background(middle));
    CHECK(glGetError() == GL_NO_ERROR);
    if (argc > 2) save(argv[2]);

    /* A lost context: a new one, and the guest makes its objects again. */
    if (lost_index != ~0u && restored_index != ~0u) {
        rt_slot only[1] = { surface_object };
        CHECK(rt_dispatch(delegate_context, lost_index, surface_delegate, only, 1, NULL, 0) == RT_OK);
        eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        eglDestroyContext(display, context);
        context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
        CHECK(eglMakeCurrent(display, surface, surface, context));
#ifdef HOST_GENERATION
        generation++;
#endif
        CHECK(rt_dispatch(delegate_context, restored_index, surface_delegate, only, 1, NULL, 0) == RT_OK);
        frame(1000000000LL + 2 * 3141592654LL);
        pixel(WIDTH / 2, (int)(WIDTH * 0.8), upper); pixel(2, 2, corner);
        printf("host: after a new context: corner %d,%d,%d upper %d,%d,%d\n", corner[0], corner[1], corner[2], upper[0], upper[1], upper[2]);
        CHECK(is_background(corner));
        CHECK(!is_background(upper) && upper[0] > upper[1]);
        CHECK(glGetError() == GL_NO_ERROR);
    }
#endif
    printf(failures ? "FAILED\n" : "ok\n");
    return failures;
}
