// ipa-gles-textures: a pixel buffer becomes an OpenGL ES texture in an iOS app
// converted to Mac Catalyst, as it does on iOS. Built into libipagles.dylib.
//
// WHY (measured 2026-12-01, macOS 27.3, Google Photos 8.2.1 and a probe)
//   CVOpenGLESTextureCacheCreate works on the Mac, and
//   CVOpenGLESTextureCacheCreateTextureFromImage then fails every time with
//   -6683 (kCVReturnPixelBufferNotOpenGLCompatible): BGRA, half-float and
//   two-plane video buffers, with or without an IOSurface, OpenGL ES 2 or 3.
//   An app that moves images between the CPU and the GPU this way (MediaPipe,
//   GPUImage, most photo and video editors, camera filters) gets no image.
//   Google Photos' editor asks again in a loop, so Edit opened on the photo
//   alone with no tools and no way back.
//
//   The refusal is CoreVideo's own. What it would do underneath works:
//   -[EAGLContext texImageIOSurface:target:internalFormat:width:height:format:type:plane:]
//   binds the buffer's IOSurface to a texture on the Mac's Metal-backed
//   OpenGL ES with no copy in either direction (the probe writes the surface
//   and reads it through GL, then clears through GL and reads the surface).
//
// WHAT
//   CVOpenGLESTextureCacheCreateTextureFromImage is interposed. The real call
//   runs first and its answer stands when it succeeds. When it fails and the
//   buffer has an IOSurface, the surface is bound here to a new texture in the
//   cache's share group, from a context of that group kept for the purpose,
//   and an object standing for the CVOpenGLESTexture is
//   returned: CFRetain and CFRelease work on it, and the four
//   CVOpenGLESTexture accessors, interposed too, answer for it. Releasing it
//   deletes the texture.
//
// WHAT IT IS NOT
//   The object is not a CVBuffer: attachments cannot be set on it and
//   CFGetTypeID does not say CVOpenGLESTexture. A buffer with no IOSurface is
//   refused as before (iOS refuses it too).

#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceRef.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { const void *replacement; const void *replacee; } \
    _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = \
    { (const void *)(unsigned long)&_replacement, (const void *)(unsigned long)&_replacee };

// The Mac Catalyst SDK does not declare the OpenGL ES half of CoreVideo; the
// functions are in the Mac's CoreVideo all the same.
typedef void *IPACache;
typedef void *IPATexture;
extern CVReturn CVOpenGLESTextureCacheCreate(CFAllocatorRef, CFDictionaryRef, void *eaglContext, CFDictionaryRef, IPACache *);
extern CVReturn CVOpenGLESTextureCacheCreateTextureFromImage(CFAllocatorRef, IPACache, CVImageBufferRef, CFDictionaryRef, unsigned target,
    int internalFormat, int width, int height, unsigned format, unsigned type, size_t planeIndex, IPATexture *);
extern unsigned CVOpenGLESTextureGetTarget(IPATexture);
extern unsigned CVOpenGLESTextureGetName(IPATexture);
extern Boolean CVOpenGLESTextureIsFlipped(IPATexture);
extern void CVOpenGLESTextureGetCleanTexCoords(IPATexture, float lowerLeft[2], float lowerRight[2], float upperRight[2], float upperLeft[2]);

enum { kMinFilter = 0x2801, kMagFilter = 0x2800, kWrapS = 0x2802, kWrapT = 0x2803,
       kLinear = 0x2601, kClampToEdge = 0x812F };

// OpenGL ES by handle, never by global lookup: desktop OpenGL is loaded in
// every Catalyst process and comes first (ipa-gles.c).
static struct {
    void (*genTextures)(int, unsigned *);
    void (*deleteTextures)(int, const unsigned *);
    void (*bindTexture)(unsigned, unsigned);
    void (*texParameteri)(unsigned, unsigned, int);
    unsigned (*getError)(void);
    void (*flush)(void);
} gl;
static Class EAGL;
static SEL sCurrent, sSetCurrent, sShareGroup, sAPI, sInit, sBindSurface;

static bool ready(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/OpenGLES.framework/OpenGLES", RTLD_LAZY | RTLD_FIRST);
        if (!h) return;
        gl.genTextures = dlsym(h, "glGenTextures");
        gl.deleteTextures = dlsym(h, "glDeleteTextures");
        gl.bindTexture = dlsym(h, "glBindTexture");
        gl.texParameteri = dlsym(h, "glTexParameteri");
        gl.getError = dlsym(h, "glGetError");
        gl.flush = dlsym(h, "glFlush");
        EAGL = objc_getClass("EAGLContext");
        sCurrent = sel_registerName("currentContext");
        sSetCurrent = sel_registerName("setCurrentContext:");
        sShareGroup = sel_registerName("sharegroup");
        sAPI = sel_registerName("API");
        sInit = sel_registerName("initWithAPI:sharegroup:");
        sBindSurface = sel_registerName("texImageIOSurface:target:internalFormat:width:height:format:type:plane:");
    });
    return EAGL && gl.genTextures && gl.deleteTextures && gl.bindTexture && gl.texParameteri && gl.getError && gl.flush
        && [EAGL instancesRespondToSelector:sBindSurface];
}

static id currentContext(void) { return ((id (*)(id, SEL))objc_msgSend)(EAGL, sCurrent); }
static void setCurrent(id c) { ((BOOL (*)(id, SEL, id))objc_msgSend)(EAGL, sSetCurrent, c); }
static id shareGroup(id c) { return c ? ((id (*)(id, SEL))objc_msgSend)(c, sShareGroup) : nil; }

// What a cache was made with: the share group its textures belong to, and a
// context of its own in that group for the times the caller has none current
// (CoreVideo keeps one for the same reason).
@interface IPAGLESGroup : NSObject {
@public
    id group;
    NSUInteger api;
    id own;
}
@end
@implementation IPAGLESGroup
- (id)context {
    @synchronized (self) {
        if (!own) own = ((id (*)(id, SEL, NSUInteger, id))objc_msgSend)([EAGL alloc], sInit, api, group);
        return own;
    }
}
- (void)dealloc { [own release]; [group release]; [super dealloc]; }
@end

// Runs `work` with the group's own context current and puts the caller's
// back. Never the caller's context, even when it is in the group: a refused
// surface leaves a GL error behind and a new texture is bound while it is
// made, and neither belongs in the caller's state (on iOS CoreVideo works in
// a context of its own too).
static void inGroup(IPAGLESGroup *g, void (^work)(id context)) {
    id before = [currentContext() retain];
    id own = [g context];
    setCurrent(own);
    work(own);
    gl.flush();   // the caller's context sees a change made in another one after a flush
    setCurrent(before);
    [before release];
}

@interface IPAGLESTexture : NSObject {
@public
    unsigned name, target;
    IPAGLESGroup *group;
    CVImageBufferRef image;
}
@end
@implementation IPAGLESTexture
- (void)dealloc {
    unsigned n = name;
    inGroup(group, ^(id context) { gl.deleteTextures(1, &n); });
    if (image) CFRelease(image);   // the texture keeps its surface alive, as CoreVideo's does
    [group release];
    [super dealloc];
}
@end

static const char kGroupKey;

static CVReturn ipa_CacheCreate(CFAllocatorRef allocator, CFDictionaryRef cacheAttributes, void *eaglContext, CFDictionaryRef textureAttributes, IPACache *cacheOut) {
    CVReturn rc = CVOpenGLESTextureCacheCreate(allocator, cacheAttributes, eaglContext, textureAttributes, cacheOut);
    if (rc == kCVReturnSuccess && cacheOut && *cacheOut && eaglContext && ready()) {
        IPAGLESGroup *g = [IPAGLESGroup new];
        g->group = [shareGroup((id)eaglContext) retain];
        g->api = ((NSUInteger (*)(id, SEL))objc_msgSend)((id)eaglContext, sAPI);
        objc_setAssociatedObject((id)*cacheOut, &kGroupKey, g, OBJC_ASSOCIATION_RETAIN);
        [g release];
    }
    return rc;
}

static CVReturn ipa_TextureFromImage(CFAllocatorRef allocator, IPACache cache, CVImageBufferRef image, CFDictionaryRef attributes, unsigned target,
    int internalFormat, int width, int height, unsigned format, unsigned type, size_t planeIndex, IPATexture *textureOut) {
    CVReturn rc = CVOpenGLESTextureCacheCreateTextureFromImage(allocator, cache, image, attributes, target, internalFormat, width, height, format, type, planeIndex, textureOut);
    if (rc == kCVReturnSuccess || !cache || !image || !textureOut || !ready()) return rc;
    IOSurfaceRef surface = CVPixelBufferGetIOSurface((CVPixelBufferRef)image);
    if (!surface) return rc;
    // The pool is for the group: objc_getAssociatedObject hands it back
    // autoreleased, and a render thread may never drain a pool of its own.
    @autoreleasepool {
    IPAGLESGroup *g = objc_getAssociatedObject((id)cache, &kGroupKey);
    if (!g) return rc;

    __block unsigned name = 0;
    __block BOOL bound = NO;
    inGroup(g, ^(id context) {
        gl.genTextures(1, &name);
        gl.bindTexture(target, name);
        bound = ((BOOL (*)(id, SEL, IOSurfaceRef, NSUInteger, NSUInteger, uint32_t, uint32_t, NSUInteger, NSUInteger, uint32_t))objc_msgSend)(
            context, sBindSurface, surface, target, (NSUInteger)internalFormat, (uint32_t)width, (uint32_t)height, format, type, (uint32_t)planeIndex);
        if (bound) {
            // No mipmaps exist for a surface: the default minifying filter would leave the texture incomplete.
            gl.texParameteri(target, kMinFilter, kLinear);
            gl.texParameteri(target, kMagFilter, kLinear);
            gl.texParameteri(target, kWrapS, kClampToEdge);
            gl.texParameteri(target, kWrapT, kClampToEdge);
        } else {
            gl.deleteTextures(1, &name);
            while (gl.getError() != 0) {}   // the refusal's error stays out of the group's own context
        }
        gl.bindTexture(target, 0);
    });
    if (!bound) return rc;

    IPAGLESTexture *t = [IPAGLESTexture new];
    t->name = name;
    t->target = target;
    t->group = [g retain];
    t->image = (CVImageBufferRef)CFRetain(image);
    *textureOut = t;
    return kCVReturnSuccess;
    }
}

static IPAGLESTexture *ours(IPATexture t) {
    return t && object_getClass((id)t) == [IPAGLESTexture class] ? (IPAGLESTexture *)t : nil;
}

static unsigned ipa_TextureGetTarget(IPATexture t) { IPAGLESTexture *o = ours(t); return o ? o->target : CVOpenGLESTextureGetTarget(t); }
static unsigned ipa_TextureGetName(IPATexture t) { IPAGLESTexture *o = ours(t); return o ? o->name : CVOpenGLESTextureGetName(t); }
// A pixel buffer's first row is the top of the picture and OpenGL's first row
// is the bottom: CoreVideo says so with "flipped" and these four corners.
static Boolean ipa_TextureIsFlipped(IPATexture t) { return ours(t) ? true : CVOpenGLESTextureIsFlipped(t); }
static void ipa_TextureGetCleanTexCoords(IPATexture t, float lowerLeft[2], float lowerRight[2], float upperRight[2], float upperLeft[2]) {
    if (!ours(t)) { CVOpenGLESTextureGetCleanTexCoords(t, lowerLeft, lowerRight, upperRight, upperLeft); return; }
    lowerLeft[0] = 0; lowerLeft[1] = 1;
    lowerRight[0] = 1; lowerRight[1] = 1;
    upperRight[0] = 1; upperRight[1] = 0;
    upperLeft[0] = 0; upperLeft[1] = 0;
}

DYLD_INTERPOSE(ipa_CacheCreate, CVOpenGLESTextureCacheCreate)
DYLD_INTERPOSE(ipa_TextureFromImage, CVOpenGLESTextureCacheCreateTextureFromImage)
DYLD_INTERPOSE(ipa_TextureGetTarget, CVOpenGLESTextureGetTarget)
DYLD_INTERPOSE(ipa_TextureGetName, CVOpenGLESTextureGetName)
DYLD_INTERPOSE(ipa_TextureIsFlipped, CVOpenGLESTextureIsFlipped)
DYLD_INTERPOSE(ipa_TextureGetCleanTexCoords, CVOpenGLESTextureGetCleanTexCoords)
