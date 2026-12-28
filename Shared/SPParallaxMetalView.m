#import "SPParallaxMetalView.h"
#import "SPConfig.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <CoreMotion/CoreMotion.h>
#import <simd/simd.h>

static NSString * const kSPParallaxShaderSource =
@"#include <metal_stdlib>\n"
"using namespace metal;\n"
"\n"
"struct SPUniforms {\n"
"    float2 tilt;\n"
"    float2 viewSize;\n"
"    float2 texSize;\n"
"    float strength;\n"
"    float overscanZoom;\n"
"    float focusPlane;\n"
"    float perspectiveTilt;\n"
"    float lightingEnabled;\n"
"    float invertDepth;\n"
"    float foregroundOnly;\n"
"    float showDepth;\n"
"    float maskThreshold;\n"
"    float maskSoftness;\n"
"};\n"
"\n"
"struct VOut {\n"
"    float4 position [[position]];\n"
"    float2 uv;\n"
"};\n"
"\n"
"vertex VOut sp_vertex(uint vid [[vertex_id]]) {\n"
"    float2 positions[3] = {\n"
"        float2(-1.0, -1.0),\n"
"        float2( 3.0, -1.0),\n"
"        float2(-1.0,  3.0)\n"
"    };\n"
"    float2 uvs[3] = {\n"
"        float2(0.0, 1.0),\n"
"        float2(2.0, 1.0),\n"
"        float2(0.0, -1.0)\n"
"    };\n"
"    VOut out;\n"
"    out.position = float4(positions[vid], 0.0, 1.0);\n"
"    out.uv = uvs[vid];\n"
"    return out;\n"
"}\n"
"\n"
"static float2 spAspectFillUV(float2 uv, float2 viewSize, float2 texSize, float zoom) {\n"
"    float vAspect = max(viewSize.x / max(viewSize.y, 1.0), 0.001);\n"
"    float tAspect = max(texSize.x / max(texSize.y, 1.0), 0.001);\n"
"    float2 scale = float2(1.0);\n"
"    if (vAspect > tAspect) {\n"
"        scale.y = tAspect / vAspect;\n"
"    } else {\n"
"        scale.x = vAspect / tAspect;\n"
"    }\n"
"    return (uv - 0.5) * (scale / max(zoom, 1.0)) + 0.5;\n"
"}\n"
"\n"
"static float spSampleDepth(texture2d<float> depthTex, sampler s, float2 uv, float invertDepth) {\n"
"    float2 clamped = clamp(uv, 0.002, 0.998);\n"
"    float d = depthTex.sample(s, clamped).r;\n"
"    return invertDepth > 0.5 ? (1.0 - d) : d;\n"
"}\n"
"\n"
"static float3 spDepthHeatmap(float d) {\n"
"    float3 farCol  = float3(0.06, 0.08, 0.22);\n"
"    float3 midCol  = float3(0.16, 0.62, 0.88);\n"
"    float3 nearCol = float3(1.00, 0.92, 0.56);\n"
"    float3 c = mix(farCol, midCol, smoothstep(0.0, 0.55, d));\n"
"    c = mix(c, nearCol, smoothstep(0.45, 1.0, d));\n"
"    return c;\n"
"}\n"
"\n"
"// 28-step ray-marched Parallax Occlusion Mapping + 6-step binary refinement\n"
"static float2 spRayMarchPOM(texture2d<float> depthTex, sampler s, float2 baseUV, float2 rayDir, float focusPlane, float invertDepth, thread float &hitDepth) {\n"
"    const int numLayers = 28;\n"
"    float layerStep = 1.0 / float(numLayers);\n"
"\n"
"    // Start slightly forward of the focus plane so foreground pops forward and background recedes\n"
"    float2 startUV = baseUV + rayDir * (1.0 - focusPlane);\n"
"    float2 endUV   = baseUV - rayDir * focusPlane;\n"
"    float2 deltaUV = (endUV - startUV) * layerStep;\n"
"\n"
"    float2 curUV = startUV;\n"
"    float curLayerDepth = 1.0;\n"
"    float curMapDepth = spSampleDepth(depthTex, s, curUV, invertDepth);\n"
"\n"
"    float prevMapDepth = curMapDepth;\n"
"    float prevLayerDepth = curLayerDepth;\n"
"    float2 prevUV = curUV;\n"
"\n"
"    for (int i = 0; i < numLayers; i++) {\n"
"        if (curLayerDepth <= curMapDepth) {\n"
"            break;\n"
"        }\n"
"        prevUV = curUV;\n"
"        prevLayerDepth = curLayerDepth;\n"
"        prevMapDepth = curMapDepth;\n"
"\n"
"        curUV += deltaUV;\n"
"        curLayerDepth -= layerStep;\n"
"        curMapDepth = spSampleDepth(depthTex, s, curUV, invertDepth);\n"
"    }\n"
"\n"
"    // Binary refinement for razor-smooth silhouettes without stair-stepping\n"
"    float2 loUV = prevUV;\n"
"    float hiLayer = prevLayerDepth;\n"
"    float2 hiUV = curUV;\n"
"    float loLayer = curLayerDepth;\n"
"    float2 bestUV = curUV;\n"
"    float bestDepth = curMapDepth;\n"
"\n"
"    for (int j = 0; j < 6; j++) {\n"
"        float2 midUV = (loUV + hiUV) * 0.5;\n"
"        float midLayer = (hiLayer + loLayer) * 0.5;\n"
"        float midMap = spSampleDepth(depthTex, s, midUV, invertDepth);\n"
"        if (midLayer <= midMap) {\n"
"            hiUV = midUV;\n"
"            loLayer = midLayer;\n"
"            bestUV = midUV;\n"
"            bestDepth = midMap;\n"
"        } else {\n"
"            loUV = midUV;\n"
"            hiLayer = midLayer;\n"
"        }\n"
"    }\n"
"\n"
"    // Smooth interpolation fallback against steep cliff spikes\n"
"    float afterDiff = curMapDepth - curLayerDepth;\n"
"    float beforeDiff = prevLayerDepth - prevMapDepth;\n"
"    float denom = max(afterDiff + beforeDiff, 0.0001);\n"
"    float w = clamp(afterDiff / denom, 0.0, 1.0);\n"
"    float2 linearUV = mix(curUV, prevUV, w);\n"
"    float edgeJump = abs(curMapDepth - prevMapDepth);\n"
"    float2 finalUV = mix(bestUV, linearUV, smoothstep(0.08, 0.28, edgeJump) * 0.35);\n"
"\n"
"    hitDepth = bestDepth;\n"
"    return clamp(finalUV, 0.001, 0.999);\n"
"}\n"
"\n"
"fragment float4 sp_fragment(VOut in [[stage_in]],\n"
"                            constant SPUniforms &u [[buffer(0)]],\n"
"                            texture2d<float> colorTex [[texture(0)]],\n"
"                            texture2d<float> depthTex [[texture(1)]],\n"
"                            texture2d<float> fgTex [[texture(2)]]) {\n"
"    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);\n"
"\n"
"    // Subtle 3D window perspective foreshortening\n"
"    float2 centered = in.uv - 0.5;\n"
"    float persp = u.perspectiveTilt * 0.045;\n"
"    float2 warped = centered;\n"
"    float z = 1.0 + (centered.x * u.tilt.x + centered.y * u.tilt.y) * persp * 2.2;\n"
"    warped = centered / max(z, 0.85) + 0.5;\n"
"\n"
"    float2 baseUV = spAspectFillUV(warped, u.viewSize, u.texSize, u.overscanZoom);\n"
"    // Mild perspective compensation keeps edges locked inside overscan\n"
"    float maxShift = clamp((u.overscanZoom - 1.0) * 0.72, 0.015, 0.14);\n"
"    float2 rayDir = clamp(u.tilt * u.strength * 0.046, -maxShift, maxShift);\n"
"\n"
"    float hitDepth = 0.0;\n"
"    float2 sampleUV = spRayMarchPOM(depthTex, s, baseUV, rayDir, u.focusPlane, u.invertDepth, hitDepth);\n"
"\n"
"    if (u.foregroundOnly > 0.5) {\n"
"        // Live GPU Clock Depth cutout using exact same ray-marched UV & depth map (0ms slider feedback!)\n"
"        float lo = max(u.maskThreshold - u.maskSoftness * 0.5, 0.0);\n"
"        float hi = min(u.maskThreshold + u.maskSoftness * 0.5, 1.0);\n"
"        float a = smoothstep(lo, max(hi, lo + 0.001), hitDepth);\n"
"        if (a < 0.008) {\n"
"            return float4(0.0);\n"
"        }\n"
"        float4 fg = colorTex.sample(s, sampleUV);\n"
"        if (u.lightingEnabled > 0.5) {\n"
"            float lightDelta = dot(u.tilt, float2(-0.6, -0.5)) * 0.055 * smoothstep(0.45, 1.0, hitDepth);\n"
"            fg.rgb = clamp(fg.rgb * (1.0 + lightDelta), 0.0, 1.0);\n"
"        }\n"
"        return float4(fg.rgb * a, a);\n"
"    }\n"
"\n"
"    if (u.showDepth > 0.5) {\n"
"        float d = spSampleDepth(depthTex, s, baseUV, u.invertDepth);\n"
"        return float4(spDepthHeatmap(d), 1.0);\n"
"    }\n"
"\n"
"    float4 col = colorTex.sample(s, sampleUV);\n"
"\n"
"    // Gentle micro-chromatic parallax shimmer on bright highlights + depth rim lighting\n"
"    if (u.lightingEnabled > 0.5) {\n"
"        float eps = 0.004;\n"
"        float dL = spSampleDepth(depthTex, s, sampleUV - float2(eps, 0.0), u.invertDepth);\n"
"        float dR = spSampleDepth(depthTex, s, sampleUV + float2(eps, 0.0), u.invertDepth);\n"
"        float dU = spSampleDepth(depthTex, s, sampleUV - float2(0.0, eps), u.invertDepth);\n"
"        float dD = spSampleDepth(depthTex, s, sampleUV + float2(0.0, eps), u.invertDepth);\n"
"        float3 nrm = normalize(float3((dL - dR) * 5.0, (dU - dD) * 5.0, 1.0));\n"
"        float3 lightDir = normalize(float3(-u.tilt.x * 0.9, -u.tilt.y * 0.9, 1.0));\n"
"        float ndl = clamp(dot(nrm, lightDir), 0.0, 1.0);\n"
"        float nearMask = smoothstep(0.32, 0.95, hitDepth);\n"
"        float rim = (1.0 - max(nrm.z, 0.0)) * ndl * nearMask;\n"
"        float lum = dot(col.rgb, float3(0.299, 0.587, 0.114));\n"
"        col.rgb *= (0.94 + 0.10 * ndl);\n"
"        col.rgb += col.rgb * rim * 0.24;\n"
"        // Subtle specular lift on bright emissive midground (like spell beams / neon / sun)\n"
"        col.rgb += float3(1.0) * smoothstep(0.78, 1.0, lum) * length(u.tilt) * 0.03;\n"
"    }\n"
"\n"
"    return float4(clamp(col.rgb, 0.0, 1.0), 1.0);\n"
"}\n";

typedef struct {
    simd_float2 tilt;
    simd_float2 viewSize;
    simd_float2 texSize;
    float strength;
    float overscanZoom;
    float focusPlane;
    float perspectiveTilt;
    float lightingEnabled;
    float invertDepth;
    float foregroundOnly;
    float showDepth;
    float maskThreshold;
    float maskSoftness;
} SPUniforms;

#pragma mark - SPMotionHub

@interface SPMotionHub ()
@property (nonatomic, strong) CMMotionManager *motionManager;
@property (nonatomic, strong) NSHashTable *consumers;
@property (nonatomic, strong) NSOperationQueue *motionQueue;
@property (nonatomic, assign) double neutralPitch;
@property (nonatomic, assign) double neutralRoll;
@property (nonatomic, assign) BOOL hasBaseline;
@property (nonatomic, assign) BOOL autoRecenter;
@property (nonatomic, assign) double sensitivity;
@property (nonatomic, assign) double smoothingAlpha;
@property (nonatomic, assign) BOOL invertX;
@property (nonatomic, assign) BOOL invertY;
@property (nonatomic, assign) CGPoint smoothedTilt;
@property (nonatomic, assign) BOOL running;
@end

@implementation SPMotionHub

+ (instancetype)sharedHub {
    static SPMotionHub *hub = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        hub = [[SPMotionHub alloc] init];
    });
    return hub;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _motionManager = [[CMMotionManager alloc] init];
        _motionManager.deviceMotionUpdateInterval = 1.0 / 60.0;
        _consumers = [NSHashTable weakObjectsHashTable];
        _motionQueue = [[NSOperationQueue alloc] init];
        _motionQueue.name = @"com.light.spatial26.motion";
        _motionQueue.maxConcurrentOperationCount = 1;
        _autoRecenter = YES;
        _sensitivity = 1.0;
        _smoothingAlpha = 0.14;
        _smoothedTilt = CGPointZero;
        [self applyConfig:[SPConfig loadPreferences]];
    }
    return self;
}

- (void)applyConfig:(NSDictionary *)prefs {
    self.sensitivity = [SPConfig doubleForKey:kSPKeyTiltSensitivity inPrefs:prefs];
    self.smoothingAlpha = [SPConfig doubleForKey:kSPKeySmoothingAlpha inPrefs:prefs];
    self.autoRecenter = [SPConfig boolForKey:kSPKeyAutoRecenter inPrefs:prefs];
    self.invertX = [SPConfig boolForKey:kSPKeyInvertX inPrefs:prefs];
    self.invertY = [SPConfig boolForKey:kSPKeyInvertY inPrefs:prefs];
}

- (CGPoint)currentTilt {
    return self.smoothedTilt;
}

- (BOOL)isRunning {
    return self.running;
}

- (void)recenter {
    self.hasBaseline = NO;
}

- (void)addConsumer:(id)consumer {
    if (!consumer) return;
    @synchronized (self) {
        [self.consumers addObject:consumer];
        if (!self.running) {
            [self startUpdates];
        }
    }
}

- (void)removeConsumer:(id)consumer {
    if (!consumer) return;
    @synchronized (self) {
        [self.consumers removeObject:consumer];
        if (self.consumers.allObjects.count == 0 && self.running) {
            [self stopUpdates];
        }
    }
}

- (void)startUpdates {
    if (self.running || !self.motionManager.isDeviceMotionAvailable) return;
    self.running = YES;
    self.hasBaseline = NO;

    __weak typeof(self) weakSelf = self;
    [self.motionManager startDeviceMotionUpdatesToQueue:self.motionQueue
                                            withHandler:^(CMDeviceMotion *motion, NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self || !motion || error) return;

        double pitch = motion.attitude.pitch;
        double roll = motion.attitude.roll;

        // Also blend gravity for rock-solid portrait hold detection
        double gx = motion.gravity.x;
        double gy = motion.gravity.y;

        if (!self.hasBaseline) {
            self.neutralPitch = pitch;
            self.neutralRoll = roll;
            self.hasBaseline = YES;
        }

        double dRoll = roll - self.neutralRoll;
        double dPitch = pitch - self.neutralPitch;

        // Wrap roll delta smoothly around [-pi, pi]
        if (dRoll > M_PI) dRoll -= 2.0 * M_PI;
        if (dRoll < -M_PI) dRoll += 2.0 * M_PI;

        // Auto-recenter gently when held steady near a new angle (feels effortless like iOS 26)
        if (self.autoRecenter) {
            double rate = 0.010;
            self.neutralPitch += dPitch * rate;
            self.neutralRoll += dRoll * rate;
        }

        // Normalize ~22 degrees (0.38 rad) to full parallax deflection
        double range = 0.38 / MAX(self.sensitivity, 0.2);
        double nx = dRoll / range;
        double ny = -dPitch / range;

        // Mild orientation safety when phone is held upside-down
        if (gy > 0.7 && fabs(gx) < 0.5) {
            nx = -nx;
            ny = -ny;
        }

        if (self.invertX) nx = -nx;
        if (self.invertY) ny = -ny;

        // Soft tanh compression gives rubbery iOS 26 edge deceleration at extreme tilts
        nx = tanh(nx * 1.15);
        ny = tanh(ny * 1.15);

        double alpha = fmin(fmax(self.smoothingAlpha, 0.03), 0.5);
        CGPoint prev = self.smoothedTilt;
        self.smoothedTilt = CGPointMake(prev.x + (nx - prev.x) * alpha,
                                        prev.y + (ny - prev.y) * alpha);
    }];
}

- (void)stopUpdates {
    if (!self.running) return;
    self.running = NO;
    [self.motionManager stopDeviceMotionUpdates];
    self.hasBaseline = NO;
}

@end

#pragma mark - SPParallaxMetalView

@interface SPParallaxMetalView ()
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> commandQueue;
@property (nonatomic, strong) id<MTLRenderPipelineState> pipelineState;
@property (nonatomic, strong) id<MTLTexture> colorTexture;
@property (nonatomic, strong) id<MTLTexture> depthTexture;
@property (nonatomic, strong) id<MTLTexture> foregroundTexture;
@property (nonatomic, strong) id<MTLTexture> fallbackBlackTexture;
@property (nonatomic, strong) id<MTLTexture> fallbackClearTexture;
@property (nonatomic, assign) CGSize imageSize;
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) BOOL rendering;
@end

@implementation SPParallaxMetalView

+ (Class)layerClass {
    return [CAMetalLayer class];
}

- (CAMetalLayer *)metalLayer {
    return (CAMetalLayer *)self.layer;
}

- (instancetype)initWithFrame:(CGRect)frame foregroundOnly:(BOOL)foregroundOnly {
    self = [super initWithFrame:frame];
    if (self) {
        _foregroundOnly = foregroundOnly;
        _strength = 1.15f;
        _overscanZoom = 1.10f;
        _focusPlane = 0.38f;
        _perspectiveTilt = 0.45f;
        _maskThreshold = 0.58f;
        _maskSoftness = 0.09f;
        _parallaxLighting = YES;
        _invertDepth = NO;
        _imageSize = CGSizeMake(1170, 2532);

        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        self.opaque = !foregroundOnly;

        [self setupMetal];
        [self applyPreferences:[SPConfig loadPreferences]];
    }
    return self;
}

- (void)dealloc {
    [self stopRendering];
}

- (void)setupMetal {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return;
    self.device = device;
    self.commandQueue = [device newCommandQueue];

    CAMetalLayer *ml = [self metalLayer];
    ml.device = device;
    ml.pixelFormat = MTLPixelFormatBGRA8Unorm;
    ml.framebufferOnly = YES;
    ml.opaque = !self.foregroundOnly;
    ml.contentsScale = [UIScreen mainScreen].scale;
    ml.presentsWithTransaction = NO;

    NSError *err = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:kSPParallaxShaderSource options:nil error:&err];
    if (!lib || err) {
        NSLog(@"[Spatial26] Metal shader compile failed: %@", err);
        return;
    }

    id<MTLFunction> vfn = [lib newFunctionWithName:@"sp_vertex"];
    id<MTLFunction> ffn = [lib newFunctionWithName:@"sp_fragment"];
    MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
    desc.vertexFunction = vfn;
    desc.fragmentFunction = ffn;
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    desc.colorAttachments[0].blendingEnabled = self.foregroundOnly;
    if (self.foregroundOnly) {
        // Premultiplied alpha blending over the Lock Screen clock
        desc.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
        desc.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
        desc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
        desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
        desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }

    self.pipelineState = [device newRenderPipelineStateWithDescriptor:desc error:&err];
    if (!self.pipelineState || err) {
        NSLog(@"[Spatial26] Metal pipeline failed: %@", err);
    }

    // 1x1 fallback textures so binding is always valid
    uint8_t black[4] = { 0, 0, 0, 255 };
    uint8_t clear[4] = { 0, 0, 0, 0 };
    self.fallbackBlackTexture = [self make1x1TextureWithBytes:black];
    self.fallbackClearTexture = [self make1x1TextureWithBytes:clear];
}

- (id<MTLTexture>)make1x1TextureWithBytes:(const uint8_t *)bytes {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:1
                                                                                 height:1
                                                                              mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [self.device newTextureWithDescriptor:td];
    [tex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:bytes bytesPerRow:4];
    return tex;
}

- (id<MTLTexture>)textureFromImage:(UIImage *)image grayscale:(BOOL)grayscale {
    if (!image || !self.device) return nil;
    CGImageRef cg = image.CGImage;
    if (!cg) return nil;

    size_t width = CGImageGetWidth(cg);
    size_t height = CGImageGetHeight(cg);
    if (width == 0 || height == 0) return nil;

    // Cap texture dimension for iPhone X VRAM safety
    size_t maxDim = 2560;
    if (width > maxDim || height > maxDim) {
        double s = (double)maxDim / (double)MAX(width, height);
        width = MAX((size_t)llround(width * s), 1);
        height = MAX((size_t)llround(height * s), 1);
    }

    if (grayscale) {
        size_t bytesPerRow = width;
        uint8_t *buf = calloc(height, bytesPerRow);
        if (!buf) return nil;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(buf, width, height, 8, bytesPerRow, cs, (CGBitmapInfo)kCGImageAlphaNone);
        CGColorSpaceRelease(cs);
        if (!ctx) { free(buf); return nil; }
        CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), cg);
        CGContextRelease(ctx);

        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                      width:width
                                                                                     height:height
                                                                                  mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> tex = [self.device newTextureWithDescriptor:td];
        [tex replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:buf bytesPerRow:bytesPerRow];
        free(buf);
        return tex;
    }

    size_t bytesPerRow = width * 4;
    uint8_t *buf = calloc(height, bytesPerRow);
    if (!buf) return nil;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, width, height, 8, bytesPerRow, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(buf); return nil; }
    CGContextClearRect(ctx, CGRectMake(0, 0, width, height));
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), cg);
    CGContextRelease(ctx);

    // Un-premultiply foreground texture so shader controls premultiplication cleanly
    if (self.foregroundOnly) {
        size_t count = width * height;
        for (size_t i = 0; i < count; i++) {
            uint8_t *px = buf + i * 4;
            uint8_t a = px[3];
            if (a > 0 && a < 255) {
                px[0] = (uint8_t)MIN((int)px[0] * 255 / a, 255);
                px[1] = (uint8_t)MIN((int)px[1] * 255 / a, 255);
                px[2] = (uint8_t)MIN((int)px[2] * 255 / a, 255);
            }
        }
    }

    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:width
                                                                                 height:height
                                                                              mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> tex = [self.device newTextureWithDescriptor:td];
    [tex replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0 withBytes:buf bytesPerRow:bytesPerRow];
    free(buf);
    return tex;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat scale = self.window.screen.scale ?: [UIScreen mainScreen].scale;
    CGSize size = self.bounds.size;
    CAMetalLayer *ml = [self metalLayer];
    ml.contentsScale = scale;
    ml.drawableSize = CGSizeMake(MAX(size.width * scale, 1.0), MAX(size.height * scale, 1.0));
    if (self.hasLoadedTextures && !self.rendering) {
        [self renderFrame];
    }
}

- (BOOL)hasLoadedTextures {
    return self.colorTexture != nil && self.depthTexture != nil;
}

- (void)applyPreferences:(NSDictionary *)prefs {
    self.strength = (float)[SPConfig doubleForKey:kSPKeyStrength inPrefs:prefs];
    self.overscanZoom = (float)[SPConfig doubleForKey:kSPKeyOverscanZoom inPrefs:prefs];
    self.focusPlane = (float)[SPConfig doubleForKey:kSPKeyFocusPlane inPrefs:prefs];
    self.perspectiveTilt = (float)[SPConfig doubleForKey:kSPKeyPerspectiveTilt inPrefs:prefs];
    self.maskThreshold = (float)[SPConfig doubleForKey:kSPKeyDepthMaskThreshold inPrefs:prefs];
    self.maskSoftness = (float)[SPConfig doubleForKey:kSPKeyDepthMaskSoftness inPrefs:prefs];
    self.parallaxLighting = [SPConfig boolForKey:kSPKeyParallaxLighting inPrefs:prefs];
    self.invertDepth = [SPConfig boolForKey:kSPKeyInvertDepth inPrefs:prefs];
    [[SPMotionHub sharedHub] applyConfig:prefs];
    if (self.hasLoadedTextures && !self.rendering) {
        [self renderFrame];
    }
}

- (BOOL)reloadAssetsFromDisk {
    NSString *wpPath = [SPConfig wallpaperPath];
    NSString *dpPath = [SPConfig depthPath];

    UIImage *wp = [UIImage imageWithContentsOfFile:wpPath];
    UIImage *dp = [UIImage imageWithContentsOfFile:dpPath];
    UIImage *fg = nil;

    if (!wp || !dp) {
        [self clearAssets];
        return NO;
    }

    [self setWallpaperImage:wp depthImage:dp foregroundImage:fg];
    return YES;
}

- (void)setWallpaperImage:(UIImage *)wallpaper depthImage:(UIImage *)depth foregroundImage:(UIImage *)foreground {
    if (wallpaper) {
        self.colorTexture = [self textureFromImage:wallpaper grayscale:NO];
        if (wallpaper.CGImage) {
            self.imageSize = CGSizeMake(CGImageGetWidth(wallpaper.CGImage), CGImageGetHeight(wallpaper.CGImage));
        }
    }
    if (depth) {
        self.depthTexture = [self textureFromImage:depth grayscale:YES];
        if (!wallpaper && depth.CGImage) {
            self.imageSize = CGSizeMake(CGImageGetWidth(depth.CGImage), CGImageGetHeight(depth.CGImage));
        }
    }
    if (foreground) {
        self.foregroundTexture = [self textureFromImage:foreground grayscale:NO];
    }
    if (self.hasLoadedTextures) {
        [self renderFrame];
    }
}

- (void)clearAssets {
    self.colorTexture = nil;
    self.depthTexture = nil;
    self.foregroundTexture = nil;
}

- (void)recenter {
    [[SPMotionHub sharedHub] recenter];
}

- (void)startRendering {
    if (self.rendering) return;
    if (!self.pipelineState || !self.hasLoadedTextures) return;

    self.rendering = YES;
    [[SPMotionHub sharedHub] addConsumer:self];

    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayLink:)];
    if (@available(iOS 15.0, *)) {
        self.displayLink.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);
    } else {
        self.displayLink.preferredFramesPerSecond = 60;
    }
    [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    [self renderFrame];
}

- (void)stopRendering {
    if (!self.rendering) return;
    self.rendering = NO;
    [self.displayLink invalidate];
    self.displayLink = nil;
    [[SPMotionHub sharedHub] removeConsumer:self];
}

- (void)onDisplayLink:(CADisplayLink *)link {
    if (!self.window || self.hidden || self.alpha < 0.01) return;
    [self renderFrame];
}

- (void)renderFrame {
    if (!self.pipelineState || !self.commandQueue || !self.hasLoadedTextures) return;
    CAMetalLayer *ml = [self metalLayer];
    if (ml.drawableSize.width <= 1.0 || ml.drawableSize.height <= 1.0) return;

    id<CAMetalDrawable> drawable = [ml nextDrawable];
    if (!drawable) return;

    CGPoint tilt = self.manualTiltActive ? self.manualTilt : [SPMotionHub sharedHub].currentTilt;

    SPUniforms u;
    u.tilt = simd_make_float2((float)tilt.x, (float)tilt.y);
    u.viewSize = simd_make_float2((float)MAX(self.bounds.size.width, 1.0),
                                  (float)MAX(self.bounds.size.height, 1.0));
    u.texSize = simd_make_float2((float)MAX(self.imageSize.width, 1.0),
                                 (float)MAX(self.imageSize.height, 1.0));
    u.strength = self.strength;
    u.overscanZoom = self.overscanZoom;
    u.focusPlane = self.focusPlane;
    u.perspectiveTilt = self.perspectiveTilt;
    u.lightingEnabled = self.parallaxLighting ? 1.0f : 0.0f;
    u.invertDepth = self.invertDepth ? 1.0f : 0.0f;
    u.foregroundOnly = self.foregroundOnly ? 1.0f : 0.0f;
    u.showDepth = self.showDepthPreview ? 1.0f : 0.0f;
    u.maskThreshold = self.maskThreshold;
    u.maskSoftness = self.maskSoftness;

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = drawable.texture;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    rpd.colorAttachments[0].clearColor = self.foregroundOnly
        ? MTLClearColorMake(0, 0, 0, 0)
        : MTLClearColorMake(0, 0, 0, 1);

    id<MTLCommandBuffer> cmdBuf = [self.commandQueue commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:rpd];
    [enc setRenderPipelineState:self.pipelineState];
    [enc setFragmentBytes:&u length:sizeof(SPUniforms) atIndex:0];
    [enc setFragmentTexture:(self.colorTexture ?: self.fallbackBlackTexture) atIndex:0];
    [enc setFragmentTexture:(self.depthTexture ?: self.fallbackBlackTexture) atIndex:1];
    [enc setFragmentTexture:(self.foregroundTexture ?: self.fallbackClearTexture) atIndex:2];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [enc endEncoding];

    [cmdBuf presentDrawable:drawable];
    [cmdBuf commit];
}

@end
