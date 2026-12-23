#import <Metal/Metal.h>
#import <os/lock.h>
#import <simd/simd.h>
#import "launcher.h"

#define SLOTS 2
#define RING 3
#define RECORD 18
#define PICTURE_BYTES (128 * 1024 * 1024)

typedef void (*PostPass)(void *, void *, void *, void *, uint32_t, uint32_t, float);
extern void blood_mac_set_post_pass(uint64_t host, PostPass fn, void *ctx);
extern uint64_t blood_mac_set_external_texture(uint64_t host, uint64_t slot, uint64_t kind, uint64_t object, uint64_t flags);

typedef struct {
    vector_float4 rect, top, bottom, edge_top, edge_bottom;
    float radius, border, sigma, turn;
} Box;

typedef struct {
    vector_float4 rect;
    float scale, caret, anchor, flash;
    uint32_t flags;
    uint32_t pairs[60];
} Led;

typedef struct {
    vector_float4 panel;
    vector_float2 viewport;
    float scale, progress;
    int32_t animation, backdrop;
} Frame;

enum { KIND_BOX, KIND_LED, KIND_PICTURE_FIT, KIND_PICTURE_FILL, KIND_SHADOW };

static id<MTLDevice> g_device;
static id<MTLCommandQueue> g_queue;
static id<MTLRenderPipelineState> g_box, g_shadow, g_led, g_picture, g_frame;
static id<MTLTexture> g_ring[SLOTS][RING];
static unsigned g_turn[SLOTS];
static os_unfair_lock g_lock = OS_UNFAIR_LOCK_INIT;
static Frame g_state = { .progress = 1 };
static NSMutableDictionary<NSString *, id> *g_pictures;
static NSMutableArray<NSString *> *g_picture_order;
static size_t g_picture_total;
static dispatch_queue_t g_loader;

static id<MTLRenderPipelineState> pipeline(id<MTLLibrary> lib, NSString *name, MTLPixelFormat format, bool blend) {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [lib newFunctionWithName:@"fill_vs"];
    d.fragmentFunction = [lib newFunctionWithName:name];
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = format;
    c.blendingEnabled = blend;
    c.sourceRGBBlendFactor = c.sourceAlphaBlendFactor = MTLBlendFactorOne;
    c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [g_device newRenderPipelineStateWithDescriptor:d error:&error];
    if (!state) NSLog(@"Cannot build %@: %@", name, error);
    return state;
}

static void post_pass(void *ctx, void *device, void *command, void *target, uint32_t w, uint32_t h, float scale) {
    (void)ctx;
    (void)device;
    os_unfair_lock_lock(&g_lock);
    Frame frame = g_state;
    os_unfair_lock_unlock(&g_lock);
    if (frame.progress >= 1 && !frame.backdrop) return;
    id<MTLCommandBuffer> buffer = (__bridge id<MTLCommandBuffer>)command;
    id<MTLTexture> out = (__bridge id<MTLTexture>)target;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:out.width height:out.height mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModePrivate;
    static id<MTLTexture> copy;
    if (copy.width != out.width || copy.height != out.height) copy = [g_device newTextureWithDescriptor:d];
    id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
    [blit copyFromTexture:out toTexture:copy];
    [blit endEncoding];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = out;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    frame.scale = scale;
    frame.viewport = simd_make_float2(out.width / scale, out.height / scale);
    [encoder setRenderPipelineState:g_frame];
    [encoder setFragmentTexture:copy atIndex:0];
    [encoder setFragmentBytes:&frame length:sizeof frame atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
}

uint64_t bl_draw_open(uint64_t host) {
    @autoreleasepool {
        if (!g_device) {
            g_device = MTLCreateSystemDefaultDevice();
            g_queue = [g_device newCommandQueue];
            g_pictures = [NSMutableDictionary new];
            g_picture_order = [NSMutableArray new];
            g_loader = dispatch_queue_create("pictures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, 0));
            NSError *error = nil;
            NSString *source = [NSString stringWithContentsOfFile:bl_resource(@"shaders.metal") encoding:NSUTF8StringEncoding error:&error];
            id<MTLLibrary> lib = source ? [g_device newLibraryWithSource:source options:nil error:&error] : nil;
            if (!lib) {
                NSLog(@"Cannot load shaders: %@", error);
                return 0;
            }
            g_box = pipeline(lib, @"box_fs", MTLPixelFormatBGRA8Unorm, true);
            g_shadow = pipeline(lib, @"shadow_fs", MTLPixelFormatBGRA8Unorm, true);
            g_led = pipeline(lib, @"led_fs", MTLPixelFormatBGRA8Unorm, true);
            g_picture = pipeline(lib, @"picture_fs", MTLPixelFormatBGRA8Unorm, true);
            g_frame = pipeline(lib, @"frame_fs", MTLPixelFormatBGRA8Unorm_sRGB, false);
        }
        blood_mac_set_post_pass(host, post_pass, NULL);
        return 1;
    }
}

uint64_t bl_draw_frame(uint64_t animation, float progress, float x, float y, float w, float h, uint64_t backdrop) {
    os_unfair_lock_lock(&g_lock);
    g_state.animation = (int32_t)animation;
    g_state.progress = progress;
    g_state.panel = simd_make_float4(x, y, w, h);
    g_state.backdrop = (int32_t)backdrop;
    os_unfair_lock_unlock(&g_lock);
    return 1;
}

static id load_picture(NSString *spec) {
    CGImageRef image = bl_picture(spec);
    if (!image) return NSNull.null;
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
    CGColorSpaceRelease(space);
    id texture = NSNull.null;
    if (ctx) {
        CGContextSetBlendMode(ctx, kCGBlendModeCopy);
        CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
        d.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> t = [g_device newTextureWithDescriptor:d];
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:CGBitmapContextGetData(ctx) bytesPerRow:w * 4];
        if (t) texture = t;
        CGContextRelease(ctx);
    }
    CGImageRelease(image);
    return texture;
}

static size_t picture_bytes(id picture) {
    return [picture conformsToProtocol:@protocol(MTLTexture)] ? ((id<MTLTexture>)picture).width * ((id<MTLTexture>)picture).height * 4 : 0;
}

static void keep_picture(NSString *spec, id picture) {
    g_picture_total += picture_bytes(picture) - picture_bytes(g_pictures[spec]);
    g_pictures[spec] = picture;
    [g_picture_order removeObject:spec];
    [g_picture_order addObject:spec];
    while (g_picture_total > PICTURE_BYTES && g_picture_order.count > 1) {
        NSString *oldest = g_picture_order.firstObject;
        g_picture_total -= picture_bytes(g_pictures[oldest]);
        [g_pictures removeObjectForKey:oldest];
        [g_picture_order removeObjectAtIndex:0];
    }
}

static id picture(NSString *spec, bool wait) {
    id found = g_pictures[spec];
    if (found && !(wait && [found isKindOfClass:NSNumber.class])) return found;
    if (wait || [spec hasPrefix:@"glyph:"] || [spec hasPrefix:@"svg:"]) {
        found = load_picture(spec);
        keep_picture(spec, found);
        return found;
    }
    g_pictures[spec] = @0;
    dispatch_async(g_loader, ^{
        @autoreleasepool {
            id loaded = load_picture(spec);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!g_pictures[spec]) return;
                keep_picture(spec, loaded);
                bl_emit(@[ @"picture" ]);
            });
        }
    });
    return nil;
}

uint64_t bl_forget_icons(void) {
    @autoreleasepool {
        for (NSString *spec in g_picture_order.copy) {
            if (![spec hasPrefix:@"icon:"]) continue;
            g_picture_total -= picture_bytes(g_pictures[spec]);
            [g_pictures removeObjectForKey:spec];
            [g_picture_order removeObject:spec];
        }
        return 1;
    }
}

uint64_t bl_picture_state(const uint8_t *bytes, uint64_t len, uint64_t wait) {
    @autoreleasepool {
        id found = picture(bl_string(bytes, len), wait);
        return found == NSNull.null ? 2 : [found conformsToProtocol:@protocol(MTLTexture)] ? 1 : 0;
    }
}

static vector_float4 ink(float rgb, float alpha) {
    uint32_t c = (uint32_t)rgb;
    return simd_make_float4((c >> 16) / 255.f, ((c >> 8) & 255) / 255.f, (c & 255) / 255.f, 1) * alpha;
}

static void scissor(id<MTLRenderCommandEncoder> e, float x, float y, float w, float h, id<MTLTexture> t) {
    float x0 = MAX(0, floorf(x)), y0 = MAX(0, floorf(y));
    float x1 = MIN((float)t.width, ceilf(x + w)), y1 = MIN((float)t.height, ceilf(y + h));
    MTLScissorRect rect = { (NSUInteger)x0, (NSUInteger)y0, (NSUInteger)MAX(0, x1 - x0), (NSUInteger)MAX(0, y1 - y0) };
    [e setScissorRect:rect];
}

uint64_t bl_draw_layer(uint64_t host, uint64_t slot, float w, float h, float scale, const float *records, uint64_t count,
                       const uint32_t *led, uint64_t led_count, const uint8_t *specs, uint64_t specs_len, uint64_t wait) {
    if (slot < 1 || slot > SLOTS || !g_box) return 0;
    @autoreleasepool {
        unsigned turn = g_turn[slot - 1]++ % RING;
        NSUInteger pw = (NSUInteger)lroundf(w * scale), ph = (NSUInteger)lroundf(h * scale);
        id<MTLTexture> target = g_ring[slot - 1][turn];
        if (target.width != pw || target.height != ph) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:pw height:ph mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
            d.storageMode = MTLStorageModePrivate;
            target = g_ring[slot - 1][turn] = [g_device newTextureWithDescriptor:d];
        }
        NSArray<NSString *> *pictures = [bl_string(specs, specs_len) componentsSeparatedByString:@"\x1f"];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> buffer = [g_queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [buffer renderCommandEncoderWithDescriptor:pass];
        for (uint64_t i = 0; i + RECORD <= count; i += RECORD) {
            const float *r = records + i;
            int kind = (int)r[0];
            float x = r[1] * scale, y = r[2] * scale, bw = r[3] * scale, bh = r[4] * scale;
            Box box = {
                .rect = simd_make_float4(x, y, bw, bh),
                .top = ink(r[8], r[7]), .bottom = ink(r[9], r[7]),
                .edge_top = ink(r[10], r[16]), .edge_bottom = ink(r[11], r[16]),
                .radius = r[5] * scale,
                .turn = r[17],
                .border = r[6] > 0 ? MAX(1, floorf(r[6] * scale)) : 0,
            };
            float reach = 1 + (r[17] != 0 ? bw : 0);
            if (r[14] > 0) scissor(e, r[12] * scale, r[13] * scale, r[14] * scale, r[15] * scale, target);
            switch (kind) {
                case KIND_BOX:
                    [e setRenderPipelineState:g_box];
                    [e setFragmentBytes:&box length:sizeof box atIndex:0];
                    break;
                case KIND_SHADOW:
                    box.sigma = r[6] * scale * 0.5f;
                    reach = box.sigma * 3 + 1;
                    [e setRenderPipelineState:g_shadow];
                    [e setFragmentBytes:&box length:sizeof box atIndex:0];
                    break;
                case KIND_LED: {
                    if (led_count < 63) continue;
                    Led l = { .rect = box.rect, .scale = scale, .flags = led[0], .caret = (int32_t)led[1], .anchor = (int32_t)led[2], .flash = r[7] };
                    memcpy(l.pairs, led + 3, sizeof l.pairs);
                    [e setRenderPipelineState:g_led];
                    [e setFragmentBytes:&l length:sizeof l atIndex:0];
                    break;
                }
                case KIND_PICTURE_FIT:
                case KIND_PICTURE_FILL: {
                    NSUInteger index = (NSUInteger)r[8];
                    id found = index < pictures.count ? picture(pictures[index], wait) : nil;
                    if (![found conformsToProtocol:@protocol(MTLTexture)]) continue;
                    id<MTLTexture> t = found;
                    float sx = bw / t.width, sy = bh / t.height;
                    float s = kind == KIND_PICTURE_FIT ? MIN(sx, sy) : MAX(sx, sy);
                    float iw = t.width * s, ih = t.height * s;
                    box.top = simd_make_float4(x + (bw - iw) / 2, y + (bh - ih) / 2, iw, ih);
                    if (kind == KIND_PICTURE_FIT) box.rect = box.top;
                    [e setRenderPipelineState:g_picture];
                    [e setFragmentTexture:t atIndex:0];
                    [e setFragmentBytes:&box length:sizeof box atIndex:0];
                    break;
                }
                default: continue;
            }
            if (r[14] <= 0) scissor(e, x - reach, y - reach, bw + 2 * reach, bh + 2 * reach, target);
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [e endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
        id<MTLTexture> view = [target newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB];
        return blood_mac_set_external_texture(host, slot, 0, (uint64_t)(uintptr_t)(__bridge void *)view, 1);
    }
}
