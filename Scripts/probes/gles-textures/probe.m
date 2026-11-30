// What a converted app gets when it turns a pixel buffer into an OpenGL ES
// texture through CoreVideo (see Shims/ipa-gles-textures.m and run.sh).
// One line per case; no ARC.
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

typedef int32_t (*CacheCreate)(CFAllocatorRef, CFDictionaryRef, id, CFDictionaryRef, void **);
typedef int32_t (*TexCreate)(CFAllocatorRef, void *, CVImageBufferRef, CFDictionaryRef, unsigned, int, int, int, unsigned, unsigned, size_t, void **);
static void *gl;
#define GLF(ret, name, ...) ret (*name)(__VA_ARGS__) = dlsym(gl, #name)

static int gGroupsFreed;
static void (*gOrigDealloc)(id, SEL);
static void countDealloc(id self, SEL _cmd) { gGroupsFreed++; gOrigDealloc(self, _cmd); }

int main(void) { @autoreleasepool {
    gl = dlopen("/System/Library/Frameworks/OpenGLES.framework/OpenGLES", RTLD_NOW);
    GLF(void, glBindTexture, unsigned, unsigned); GLF(void, glGetIntegerv, unsigned, int *); GLF(unsigned, glGetError, void);
    GLF(void, glGenFramebuffers, int, unsigned *); GLF(void, glBindFramebuffer, unsigned, unsigned);
    GLF(void, glFramebufferTexture2D, unsigned, unsigned, unsigned, unsigned, int); GLF(unsigned, glCheckFramebufferStatus, unsigned);
    GLF(void, glReadPixels, int, int, int, int, unsigned, unsigned, void *); GLF(void, glClearColor, float, float, float, float);
    GLF(void, glClear, unsigned); GLF(void, glFinish, void); GLF(void, glViewport, int, int, int, int); GLF(unsigned char, glIsTexture, unsigned);
    GLF(void, glGenTextures, int, unsigned *);
    CacheCreate cacheCreate = dlsym(RTLD_DEFAULT, "CVOpenGLESTextureCacheCreate");
    TexCreate texCreate = dlsym(RTLD_DEFAULT, "CVOpenGLESTextureCacheCreateTextureFromImage");
    unsigned (*texName)(void *) = dlsym(RTLD_DEFAULT, "CVOpenGLESTextureGetName");
    unsigned (*texTarget)(void *) = dlsym(RTLD_DEFAULT, "CVOpenGLESTextureGetTarget");
    Boolean (*texFlipped)(void *) = dlsym(RTLD_DEFAULT, "CVOpenGLESTextureIsFlipped");
    void (*texCoords)(void *, float *, float *, float *, float *) = dlsym(RTLD_DEFAULT, "CVOpenGLESTextureGetCleanTexCoords");
    void (*cacheFlush)(void *, uint64_t) = dlsym(RTLD_DEFAULT, "CVOpenGLESTextureCacheFlush");
    Class EAGL = NSClassFromString(@"EAGLContext");
    Class group = NSClassFromString(@"IPAGLESGroup");
    if (group) {
        Method m = class_getInstanceMethod(group, sel_registerName("dealloc"));
        gOrigDealloc = (void *)method_setImplementation(m, (IMP)countDealloc);
    }

    // label, pixel format, plane, internal format, format, type
    struct { const char *label; OSType fmt; size_t plane; int internal; unsigned format, type; NSUInteger api; } kinds[] = {
        { "es2-bgra", kCVPixelFormatType_32BGRA, 0, 0x1908, 0x80E1, 0x1401, 2 },
        { "es2-video-luma", kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 0, 0x1909, 0x1909, 0x1401, 2 },
        { "es2-video-chroma", kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 0x190A, 0x190A, 0x1401, 2 },
        { "es3-bgra", kCVPixelFormatType_32BGRA, 0, 0x1908, 0x80E1, 0x1401, 3 },
        { "es3-half-float", kCVPixelFormatType_64RGBAHalf, 0, 0x881A, 0x1908, 0x140B, 3 },
        { "es3-video-luma", kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 0, 0x8229, 0x1903, 0x1401, 3 },
        { "es3-video-chroma", kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, 1, 0x822B, 0x8227, 0x1401, 3 },
    };
    for (size_t k = 0; k < sizeof kinds / sizeof kinds[0]; k++) @autoreleasepool {
        id c = ((id (*)(id, SEL, NSUInteger))objc_msgSend)([EAGL alloc], sel_registerName("initWithAPI:"), kinds[k].api);
        ((BOOL (*)(id, SEL, id))objc_msgSend)(EAGL, sel_registerName("setCurrentContext:"), c);
        void *cache = NULL;
        cacheCreate(NULL, NULL, c, NULL, &cache);
        CVPixelBufferRef pb = NULL;
        CVPixelBufferCreate(NULL, 64, 64, kinds[k].fmt, (CFDictionaryRef)@{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} }, &pb);
        int w = (int)CVPixelBufferGetWidthOfPlane(pb, kinds[k].plane), h = (int)CVPixelBufferGetHeightOfPlane(pb, kinds[k].plane);
        if (!w) { w = 64; h = 64; }
        void *tex = NULL;
        int32_t rc = texCreate(NULL, cache, pb, NULL, 0x0DE1, kinds[k].internal, w, h, kinds[k].format, kinds[k].type, kinds[k].plane, &tex);
        printf("%s rc=%d made=%d glerr=%u\n", kinds[k].label, rc, tex != NULL, glGetError());
        if (tex) CFRelease(tex);
        CVPixelBufferRelease(pb);
        if (cache) CFRelease(cache);
        ((BOOL (*)(id, SEL, id))objc_msgSend)(EAGL, sel_registerName("setCurrentContext:"), nil);
        [c release];
    }

    // A buffer with no IOSurface is refused, here as on iOS.
    @autoreleasepool {
        id c = ((id (*)(id, SEL, NSUInteger))objc_msgSend)([EAGL alloc], sel_registerName("initWithAPI:"), (NSUInteger)3);
        ((BOOL (*)(id, SEL, id))objc_msgSend)(EAGL, sel_registerName("setCurrentContext:"), c);
        void *cache = NULL; cacheCreate(NULL, NULL, c, NULL, &cache);
        CVPixelBufferRef pb = NULL; CVPixelBufferCreate(NULL, 64, 64, kCVPixelFormatType_32BGRA, NULL, &pb);
        void *tex = NULL;
        int32_t rc = texCreate(NULL, cache, pb, NULL, 0x0DE1, 0x1908, 64, 64, 0x80E1, 0x1401, 0, &tex);
        printf("no-surface rc=%d made=%d glerr=%u\n", rc, tex != NULL, glGetError());
        CVPixelBufferRelease(pb); CFRelease(cache);
        ((BOOL (*)(id, SEL, id))objc_msgSend)(EAGL, sel_registerName("setCurrentContext:"), nil);
        [c release];
    }

    // The whole use: the caller's own bound texture stays bound, the CPU's
    // bytes are what GL reads, what GL draws is what the CPU reads, and the
    // texture is gone once it is released, and so is what the shim kept for
    // each of the nine caches.
    @autoreleasepool {
        id c = ((id (*)(id, SEL, NSUInteger))objc_msgSend)([EAGL alloc], sel_registerName("initWithAPI:"), (NSUInteger)3);
        ((BOOL (*)(id, SEL, id))objc_msgSend)(EAGL, sel_registerName("setCurrentContext:"), c);
        void *cache = NULL; cacheCreate(NULL, NULL, c, NULL, &cache);
        unsigned mine = 0; glGenTextures(1, &mine); glBindTexture(0x0DE1, mine);
        CVPixelBufferRef pb = NULL;
        CVPixelBufferCreate(NULL, 64, 64, kCVPixelFormatType_32BGRA, (CFDictionaryRef)@{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} }, &pb);
        CVPixelBufferLockBaseAddress(pb, 0);
        uint8_t *base = CVPixelBufferGetBaseAddress(pb);
        for (int i = 0; i < 64 * 64; i++) { uint8_t *p = base + (i / 64) * CVPixelBufferGetBytesPerRow(pb) + (i % 64) * 4; p[0] = 0x11; p[1] = 0x22; p[2] = 0x33; p[3] = 0xff; }
        CVPixelBufferUnlockBaseAddress(pb, 0);
        void *tex = NULL;
        int32_t rc = texCreate(NULL, cache, pb, NULL, 0x0DE1, 0x1908, 64, 64, 0x80E1, 0x1401, 0, &tex);
        int bound = 0; glGetIntegerv(0x8069, &bound);
        unsigned name = tex ? texName(tex) : 0;
        float ll[2] = {9, 9}, lr[2], ur[2], ul[2] = {9, 9};
        if (tex) texCoords(tex, ll, lr, ur, ul);
        printf("use rc=%d target=0x%x flipped=%d lower-left=%.0f,%.0f upper-left=%.0f,%.0f callers-binding-kept=%d glerr=%u\n", rc, tex ? texTarget(tex) : 0,
            tex ? texFlipped(tex) : -1, ll[0], ll[1], ul[0], ul[1], bound == (int)mine, glGetError());
        unsigned fbo = 0; glGenFramebuffers(1, &fbo); glBindFramebuffer(0x8D40, fbo);
        glFramebufferTexture2D(0x8D40, 0x8CE0, 0x0DE1, name, 0);
        uint8_t px[4] = {0};
        glReadPixels(0, 0, 1, 1, 0x1908, 0x1401, px);
        printf("cpu-to-gl framebuffer=0x%x rgba=%02x%02x%02x%02x\n", glCheckFramebufferStatus(0x8D40), px[0], px[1], px[2], px[3]);
        glViewport(0, 0, 64, 64); glClearColor(0.5f, 0.25f, 1.0f, 1.0f); glClear(0x4000); glFinish();
        CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        base = CVPixelBufferGetBaseAddress(pb);
        printf("gl-to-cpu bgra=%02x%02x%02x%02x\n", base[0], base[1], base[2], base[3]);
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        glFramebufferTexture2D(0x8D40, 0x8CE0, 0x0DE1, 0, 0);
        if (tex) CFRetain(tex), CFRelease(tex), CFRelease(tex);
        if (cacheFlush) cacheFlush(cache, 0);
        glFinish();
        printf("released texture-gone=%d glerr=%u\n", name && !glIsTexture(name), glGetError());
        CVPixelBufferRelease(pb);
        CFRelease(cache);
        ((BOOL (*)(id, SEL, id))objc_msgSend)(EAGL, sel_registerName("setCurrentContext:"), nil);
        [c release];
    }
    printf("caches-released kept-freed=%d\n", gGroupsFreed);
} return 0; }
