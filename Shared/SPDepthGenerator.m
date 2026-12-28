#import "SPDepthGenerator.h"
#import "SPConfig.h"
#import <Vision/Vision.h>
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreImage/CoreImage.h>
#import <math.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static NSString *SPHelperBinaryPath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *jb = @"/var/jb/usr/libexec/spatial26-depth";
    if ([fm isExecutableFileAtPath:jb]) return jb;
    NSString *std = @"/usr/libexec/spatial26-depth";
    if ([fm isExecutableFileAtPath:std]) return std;
    return jb;
}

static void SPNotifyProgress(SPDepthProgressBlock cb, float p, NSString *msg) {
    if (!cb) return;
    dispatch_async(dispatch_get_main_queue(), ^{ cb(p, msg); });
}

static UIImage *SPNormalizeAndCropImage(UIImage *image, CGFloat targetAspect, CGFloat maxWidth) {
    if (!image) return nil;

    // Render with upright orientation first
    CGSize srcSize = image.size;
    if (srcSize.width <= 0 || srcSize.height <= 0) return nil;

    CGFloat outW = maxWidth;
    CGFloat outH = floor(outW / MAX(targetAspect, 0.25));
    CGFloat srcAspect = srcSize.width / srcSize.height;

    CGRect drawRect;
    if (srcAspect > targetAspect) {
        CGFloat scaledH = outH;
        CGFloat scaledW = scaledH * srcAspect;
        drawRect = CGRectMake((outW - scaledW) * 0.5, 0, scaledW, scaledH);
    } else {
        CGFloat scaledW = outW;
        CGFloat scaledH = scaledW / srcAspect;
        drawRect = CGRectMake(0, (outH - scaledH) * 0.5, scaledW, scaledH);
    }

    UIGraphicsImageRendererFormat *fmt = [[UIGraphicsImageRendererFormat alloc] init];
    fmt.scale = 1.0;
    fmt.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(outW, outH) format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [image drawInRect:drawRect];
    }];
}

static void SPNormalizeDepthBuffer(float *depth, int count) {
    if (!depth || count <= 0) return;

    // Sample up to ~20,000 points for robust 2nd-98th percentile contrast stretch
    int stride = MAX(count / 20000, 1);
    int sampleCap = (count / stride) + 1;
    float *samples = malloc(sizeof(float) * (size_t)sampleCap);
    int n = 0;
    for (int i = 0; i < count && n < sampleCap; i += stride) {
        float v = depth[i];
        if (isfinite(v)) samples[n++] = v;
    }
    if (n < 16) { free(samples); return; }

    qsort_b(samples, (size_t)n, sizeof(float), ^int(const void *a, const void *b) {
        float fa = *(const float *)a, fb = *(const float *)b;
        return (fa > fb) - (fa < fb);
    });

    float lo = samples[(int)(n * 0.02)];
    float hi = samples[(int)(n * 0.98)];
    free(samples);

    float span = hi - lo;
    if (span < 1e-5f) {
        for (int i = 0; i < count; i++) depth[i] = 0.5f;
        return;
    }

    for (int i = 0; i < count; i++) {
        float v = (depth[i] - lo) / span;
        depth[i] = fminf(fmaxf(v, 0.0f), 1.0f);
    }
}

static void SPBoxBlurSeparable(float *src, float *dst, float *tmp, int w, int h, int radius) {
    if (radius <= 0) {
        memcpy(dst, src, sizeof(float) * (size_t)w * (size_t)h);
        return;
    }
    float inv = 1.0f / (float)(radius * 2 + 1);

    // Horizontal pass
    for (int y = 0; y < h; y++) {
        float sum = 0.0f;
        int row = y * w;
        for (int x = -radius; x <= radius; x++) {
            int cx = x < 0 ? 0 : (x >= w ? w - 1 : x);
            sum += src[row + cx];
        }
        for (int x = 0; x < w; x++) {
            tmp[row + x] = sum * inv;
            int outX = x - radius; if (outX < 0) outX = 0;
            int inX  = x + radius + 1; if (inX >= w) inX = w - 1;
            sum += src[row + inX] - src[row + outX];
        }
    }

    // Vertical pass
    for (int x = 0; x < w; x++) {
        float sum = 0.0f;
        for (int y = -radius; y <= radius; y++) {
            int cy = y < 0 ? 0 : (y >= h ? h - 1 : y);
            sum += tmp[cy * w + x];
        }
        for (int y = 0; y < h; y++) {
            dst[y * w + x] = sum * inv;
            int outY = y - radius; if (outY < 0) outY = 0;
            int inY  = y + radius + 1; if (inY >= h) inY = h - 1;
            sum += tmp[inY * w + x] - tmp[outY * w + x];
        }
    }
}

static float *SPDepthFloatsFromPixelBuffer(CVPixelBufferRef pb, int *outW, int *outH) {
    if (!pb) return NULL;
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    int w = (int)CVPixelBufferGetWidth(pb);
    int h = (int)CVPixelBufferGetHeight(pb);
    size_t bpr = CVPixelBufferGetBytesPerRow(pb);
    OSType fmt = CVPixelBufferGetPixelFormatType(pb);
    uint8_t *base = CVPixelBufferGetBaseAddress(pb);

    float *buf = calloc((size_t)w * (size_t)h, sizeof(float));
    if (!buf || !base) {
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        free(buf);
        return NULL;
    }

    if (fmt == kCVPixelFormatType_OneComponent32Float || fmt == kCVPixelFormatType_DepthFloat32) {
        for (int y = 0; y < h; y++) {
            const float *row = (const float *)(base + y * bpr);
            memcpy(buf + y * w, row, sizeof(float) * (size_t)w);
        }
    } else if (fmt == kCVPixelFormatType_OneComponent8) {
        for (int y = 0; y < h; y++) {
            const uint8_t *row = base + y * bpr;
            for (int x = 0; x < w; x++) buf[y * w + x] = row[x] / 255.0f;
        }
    } else if (fmt == kCVPixelFormatType_32ARGB) {
        for (int y = 0; y < h; y++) {
            const uint8_t *row = base + y * bpr;
            for (int x = 0; x < w; x++) {
                float r = row[x * 4 + 1], g = row[x * 4 + 2], b = row[x * 4 + 3];
                buf[y * w + x] = (r + g + b) / (3.0f * 255.0f);
            }
        }
    } else if (fmt == kCVPixelFormatType_32BGRA) {
        for (int y = 0; y < h; y++) {
            const uint8_t *row = base + y * bpr;
            for (int x = 0; x < w; x++) {
                float b = row[x * 4 + 0], g = row[x * 4 + 1], r = row[x * 4 + 2];
                buf[y * w + x] = (r + g + b) / (3.0f * 255.0f);
            }
        }
    } else {
        // Generic CIImage fallback conversion to 8-bit gray
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        CIImage *ci = [CIImage imageWithCVPixelBuffer:pb];
        CIContext *ciCtx = [CIContext contextWithOptions:nil];
        CGImageRef cg = [ciCtx createCGImage:ci fromRect:ci.extent];
        if (!cg) { free(buf); return NULL; }
        uint8_t *gray = calloc((size_t)w * (size_t)h, 1);
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(gray, w, h, 8, w, cs, (CGBitmapInfo)kCGImageAlphaNone);
        CGColorSpaceRelease(cs);
        if (ctx) {
            CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
            CGContextRelease(ctx);
            for (int i = 0; i < w * h; i++) buf[i] = gray[i] / 255.0f;
        }
        free(gray);
        CGImageRelease(cg);
        if (outW) *outW = w;
        if (outH) *outH = h;
        return buf;
    }

    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    if (outW) *outW = w;
    if (outH) *outH = h;
    return buf;
}

static float *SPResizeFloatDepth(const float *src, int sw, int sh, int dw, int dh) {
    float *dst = calloc((size_t)dw * (size_t)dh, sizeof(float));
    if (!dst || !src) { free(dst); return NULL; }
    for (int y = 0; y < dh; y++) {
        float sy = ((float)y + 0.5f) * (float)sh / (float)dh - 0.5f;
        int y0 = (int)floorf(sy); if (y0 < 0) y0 = 0;
        int y1 = y0 + 1; if (y1 >= sh) y1 = sh - 1;
        float fy = fminf(fmaxf(sy - y0, 0.0f), 1.0f);
        for (int x = 0; x < dw; x++) {
            float sx = ((float)x + 0.5f) * (float)sw / (float)dw - 0.5f;
            int x0 = (int)floorf(sx); if (x0 < 0) x0 = 0;
            int x1 = x0 + 1; if (x1 >= sw) x1 = sw - 1;
            float fx = fminf(fmaxf(sx - x0, 0.0f), 1.0f);
            float v00 = src[y0 * sw + x0];
            float v10 = src[y0 * sw + x1];
            float v01 = src[y1 * sw + x0];
            float v11 = src[y1 * sw + x1];
            float top = v00 + (v10 - v00) * fx;
            float bot = v01 + (v11 - v01) * fx;
            dst[y * dw + x] = top + (bot - top) * fy;
        }
    }
    return dst;
}

static NSString *SPRunHelperTool(NSArray<NSString *> *args, int *outExitCode, int *outSignal) {
    NSString *bin = SPHelperBinaryPath();
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:bin]) {
        if (outExitCode) *outExitCode = 127;
        return @"ERR|Helper binary spatial26-depth missing";
    }

    int fds[2];
    if (pipe(fds) != 0) {
        if (outExitCode) *outExitCode = -1;
        return @"ERR|pipe() failed";
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO);
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, fds[0]);
    posix_spawn_file_actions_addclose(&actions, fds[1]);

    NSUInteger argc = args.count + 1;
    char **cargs = calloc(argc + 1, sizeof(char *));
    cargs[0] = strdup(bin.UTF8String);
    for (NSUInteger i = 0; i < args.count; i++) {
        cargs[i + 1] = strdup(args[i].UTF8String);
    }

    pid_t pid = 0;
    int rc = posix_spawn(&pid, bin.UTF8String, &actions, NULL, cargs, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(fds[1]);
    for (NSUInteger i = 0; i < argc; i++) free(cargs[i]);
    free(cargs);

    if (rc != 0) {
        close(fds[0]);
        if (outExitCode) *outExitCode = rc;
        return [NSString stringWithFormat:@"ERR|posix_spawn failed (%d)", rc];
    }

    NSMutableData *outData = [NSMutableData data];
    uint8_t buf[1024];
    ssize_t n;
    while ((n = read(fds[0], buf, sizeof(buf))) > 0) {
        [outData appendBytes:buf length:(NSUInteger)n];
    }
    close(fds[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    if (WIFEXITED(status)) {
        if (outExitCode) *outExitCode = WEXITSTATUS(status);
        if (outSignal) *outSignal = 0;
    } else if (WIFSIGNALED(status)) {
        if (outExitCode) *outExitCode = -1;
        if (outSignal) *outSignal = WTERMSIG(status);
    } else {
        if (outExitCode) *outExitCode = -1;
        if (outSignal) *outSignal = 0;
    }

    NSString *output = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"";
    // Return last non-empty line containing OK| or ERR|
    NSArray<NSString *> *lines = [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *line in [lines reverseObjectEnumerator]) {
        if ([line hasPrefix:@"OK|"] || [line hasPrefix:@"ERR|"]) return line;
    }
    return [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static float *SPRunCoreMLDepth(UIImage *image, int *outW, int *outH, NSString **outEngine, NSString **outError) {
    if (![SPConfig hasCoreMLModel]) {
        if (outError) *outError = @"CoreML model not installed";
        return NULL;
    }

    [SPConfig ensureSupportDirectoryExists];
    NSString *tmpIn = [[SPConfig supportDirectory] stringByAppendingPathComponent:@"_tmp_in.jpg"];
    NSString *tmpOut = [[SPConfig supportDirectory] stringByAppendingPathComponent:@"_tmp_depth.png"];
    NSData *jpg = UIImageJPEGRepresentation(image, 0.92f);
    if (![jpg writeToFile:tmpIn options:NSDataWritingAtomic error:nil]) {
        if (outError) *outError = @"Failed to write temporary input image";
        return NULL;
    }

    int exitCode = 0, sig = 0;
    NSString *line = SPRunHelperTool(@[tmpIn, tmpOut, [SPConfig modelPath]], &exitCode, &sig);
    [[NSFileManager defaultManager] removeItemAtPath:tmpIn error:nil];

    if (exitCode != 0 || ![line hasPrefix:@"OK|"]) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpOut error:nil];
        if (sig == SIGKILL) {
            if (outError) *outError = @"CoreML hit device memory limit";
        } else if ([line hasPrefix:@"ERR|"]) {
            if (outError) *outError = [line substringFromIndex:4];
        } else {
            if (outError) *outError = [NSString stringWithFormat:@"CoreML helper exit %d (sig %d)", exitCode, sig];
        }
        return NULL;
    }

    NSArray<NSString *> *parts = [line componentsSeparatedByString:@"|"];
    NSString *engine = parts.count > 1 ? parts[1] : @"Depth Anything V2";
    UIImage *depthImg = [UIImage imageWithContentsOfFile:tmpOut];
    [[NSFileManager defaultManager] removeItemAtPath:tmpOut error:nil];
    if (!depthImg || !depthImg.CGImage) {
        if (outError) *outError = @"CoreML output depth PNG missing";
        return NULL;
    }

    int w = (int)CGImageGetWidth(depthImg.CGImage);
    int h = (int)CGImageGetHeight(depthImg.CGImage);
    uint8_t *gray = calloc((size_t)w * (size_t)h, 1);
    if (!gray) {
        if (outError) *outError = @"Out of memory reading depth map";
        return NULL;
    }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(gray, w, h, 8, w, cs, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        free(gray);
        if (outError) *outError = @"Failed decoding depth PNG";
        return NULL;
    }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), depthImg.CGImage);
    CGContextRelease(ctx);

    float *depth = malloc(sizeof(float) * (size_t)w * (size_t)h);
    if (!depth) { free(gray); return NULL; }
    for (int i = 0; i < w * h; i++) depth[i] = gray[i] / 255.0f;
    free(gray);

    if (outW) *outW = w;
    if (outH) *outH = h;
    if (outEngine) *outEngine = engine;
    return depth;
}

static float *SPRunEmbeddedPortraitDepth(NSData *originalData, int targetW, int targetH, int *outW, int *outH) {
    if (!originalData.length) return NULL;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)originalData, NULL);
    if (!src) return NULL;

    CFDictionaryRef aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDisparity);
    if (!aux) aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDepth);
    CFRelease(src);
    if (!aux) return NULL;

    NSError *err = nil;
    AVDepthData *dd = [AVDepthData depthDataFromDictionaryRepresentation:(__bridge NSDictionary *)aux error:&err];
    CFRelease(aux);
    if (!dd || err) return NULL;

    dd = [dd depthDataByConvertingToDepthDataType:kCVPixelFormatType_DisparityFloat32];
    int dw = 0, dh = 0;
    float *raw = SPDepthFloatsFromPixelBuffer(dd.depthDataMap, &dw, &dh);
    if (!raw) return NULL;

    float *resized = SPResizeFloatDepth(raw, dw, dh, targetW, targetH);
    free(raw);
    if (outW) *outW = targetW;
    if (outH) *outH = targetH;
    return resized;
}

static float *SPRunVisionFallbackDepth(UIImage *image, int targetW, int targetH, int *outW, int *outH) {
    CGImageRef cg = image.CGImage;
    if (!cg) return NULL;

    int count = targetW * targetH;
    float *depth = calloc((size_t)count, sizeof(float));
    if (!depth) return NULL;

    // Gentle vertical baseline gradient (ground nearer than sky)
    for (int y = 0; y < targetH; y++) {
        float t = (float)y / (float)MAX(targetH - 1, 1);
        float base = 0.08f + 0.34f * t * t;
        for (int x = 0; x < targetW; x++) {
            depth[y * targetW + x] = base;
        }
    }

    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:cg options:@{}];

    // 1. Attention saliency boost
    VNGenerateAttentionBasedSaliencyImageRequest *salReq = [[VNGenerateAttentionBasedSaliencyImageRequest alloc] init];
    if ([handler performRequests:@[salReq] error:nil]) {
        VNSaliencyImageObservation *obs = salReq.results.firstObject;
        if (obs && obs.pixelBuffer) {
            int sw = 0, sh = 0;
            float *sal = SPDepthFloatsFromPixelBuffer(obs.pixelBuffer, &sw, &sh);
            if (sal) {
                float *rsal = SPResizeFloatDepth(sal, sw, sh, targetW, targetH);
                free(sal);
                if (rsal) {
                    SPNormalizeDepthBuffer(rsal, count);
                    for (int i = 0; i < count; i++) {
                        depth[i] = fmaxf(depth[i], 0.25f + rsal[i] * 0.62f);
                    }
                    free(rsal);
                }
            }
        }
    }

    // 2. Person segmentation boost (iOS 15+)
    if (@available(iOS 15.0, *)) {
        VNGeneratePersonSegmentationRequest *segReq = [[VNGeneratePersonSegmentationRequest alloc] init];
        segReq.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced;
        segReq.outputPixelFormat = kCVPixelFormatType_OneComponent8;
        if ([handler performRequests:@[segReq] error:nil]) {
            VNPixelBufferObservation *obs = segReq.results.firstObject;
            if (obs && obs.pixelBuffer) {
                int mw = 0, mh = 0;
                float *mask = SPDepthFloatsFromPixelBuffer(obs.pixelBuffer, &mw, &mh);
                if (mask) {
                    float *rmask = SPResizeFloatDepth(mask, mw, mh, targetW, targetH);
                    free(mask);
                    if (rmask) {
                        for (int i = 0; i < count; i++) {
                            if (rmask[i] > 0.1f) {
                                depth[i] = fmaxf(depth[i], 0.55f + rmask[i] * 0.43f);
                            }
                        }
                        free(rmask);
                    }
                }
            }
        }
    }

    if (outW) *outW = targetW;
    if (outH) *outH = targetH;
    return depth;
}

static BOOL SPSaveDepthPNG(const float *depth, int w, int h, NSString *path) {
    uint8_t *bytes = malloc((size_t)w * (size_t)h);
    if (!bytes) return NO;
    for (int i = 0; i < w * h; i++) {
        float v = fminf(fmaxf(depth[i], 0.0f), 1.0f);
        bytes[i] = (uint8_t)llroundf(v * 255.0f);
    }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(bytes, w, h, 8, w, cs, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(bytes); return NO; }
    CGImageRef cg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    free(bytes);
    if (!cg) return NO;
    UIImage *img = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    NSData *png = UIImagePNGRepresentation(img);
    BOOL ok = [png writeToFile:path options:NSDataWritingAtomic error:nil];
    if (ok) {
        [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @(0644) } ofItemAtPath:path error:nil];
    }
    return ok;
}

static float SPSmoothstep(float edge0, float edge1, float x) {
    float t = fminf(fmaxf((x - edge0) / MAX(edge1 - edge0, 1e-4f), 0.0f), 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static BOOL SPSaveForegroundCutout(UIImage *wallpaper, const float *depth, int w, int h,
                                   double threshold, double softness, BOOL invertDepth, NSString *path) {
    CGImageRef cg = wallpaper.CGImage;
    if (!cg || !depth) return NO;

    size_t bpr = (size_t)w * 4;
    uint8_t *rgba = calloc((size_t)h, bpr);
    if (!rgba) return NO;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba, w, h, 8, bpr, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) { CGColorSpaceRelease(cs); free(rgba); return NO; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);

    float lo = (float)MAX(threshold - softness * 0.5, 0.0);
    float hi = (float)MIN(threshold + softness * 0.5, 1.0);
    int count = w * h;
    for (int i = 0; i < count; i++) {
        float d = invertDepth ? (1.0f - depth[i]) : depth[i];
        float a = SPSmoothstep(lo, hi, d);
        uint8_t *px = rgba + i * 4;
        px[0] = (uint8_t)llroundf(px[0] * a);
        px[1] = (uint8_t)llroundf(px[1] * a);
        px[2] = (uint8_t)llroundf(px[2] * a);
        px[3] = (uint8_t)llroundf(a * 255.0f);
    }

    CGContextRef outCtx = CGBitmapContextCreate(rgba, w, h, 8, bpr, cs,
                                                kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!outCtx) { free(rgba); return NO; }
    CGImageRef outCG = CGBitmapContextCreateImage(outCtx);
    CGContextRelease(outCtx);
    free(rgba);
    if (!outCG) return NO;

    UIImage *fg = [UIImage imageWithCGImage:outCG];
    CGImageRelease(outCG);
    NSData *png = UIImagePNGRepresentation(fg);
    BOOL ok = [png writeToFile:path options:NSDataWritingAtomic error:nil];
    if (ok) {
        [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @(0644) } ofItemAtPath:path error:nil];
    }
    return ok;
}

@implementation SPDepthGenerator

+ (void)generateAssetsFromImage:(UIImage *)image
                   originalData:(NSData *)originalData
                       progress:(SPDepthProgressBlock)progress
                     completion:(SPDepthCompletionBlock)completion {
    if (!image) {
        if (completion) completion(NO, @"", @"No image provided.");
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            [SPConfig ensureSupportDirectoryExists];
            NSDictionary *prefs = [SPConfig loadPreferences];
            NSString *backend = [SPConfig stringForKey:kSPKeyPreferredBackend inPrefs:prefs];
            BOOL edgeSmoothing = [SPConfig boolForKey:kSPKeyEdgeSmoothing inPrefs:prefs];
            BOOL invertDepth = [SPConfig boolForKey:kSPKeyInvertDepth inPrefs:prefs];
            double threshold = [SPConfig doubleForKey:kSPKeyDepthMaskThreshold inPrefs:prefs];
            double softness = [SPConfig doubleForKey:kSPKeyDepthMaskSoftness inPrefs:prefs];

            SPNotifyProgress(progress, 0.12f, @"Preparing wallpaper...");
            __block CGSize screenSize = CGSizeMake(375, 812);
            dispatch_sync(dispatch_get_main_queue(), ^{
                screenSize = [UIScreen mainScreen].bounds.size;
            });
            CGFloat targetAspect = screenSize.width / MAX(screenSize.height, 1.0);
            UIImage *cropped = SPNormalizeAndCropImage(image, targetAspect, 1170.0);
            if (!cropped || !cropped.CGImage) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO, @"", @"Failed to resize wallpaper.");
                });
                return;
            }

            int targetW = (int)CGImageGetWidth(cropped.CGImage);
            int targetH = (int)CGImageGetHeight(cropped.CGImage);

            float *depthRaw = NULL;
            int rawW = 0, rawH = 0;
            NSString *engineUsed = @"";
            NSString *coreMLError = nil;

            BOOL tryCoreML = [backend isEqualToString:@"auto"] || [backend isEqualToString:@"coreml"];
            BOOL tryVision = [backend isEqualToString:@"auto"] || [backend isEqualToString:@"vision"];

            if (tryCoreML) {
                SPNotifyProgress(progress, 0.30f, @"Running Depth Anything V2 AI...");
                depthRaw = SPRunCoreMLDepth(cropped, &rawW, &rawH, &engineUsed, &coreMLError);
            }

            if (!depthRaw && [backend isEqualToString:@"auto"] && originalData.length) {
                SPNotifyProgress(progress, 0.50f, @"Checking Portrait depth data...");
                depthRaw = SPRunEmbeddedPortraitDepth(originalData, targetW, targetH, &rawW, &rawH);
                if (depthRaw) engineUsed = @"Embedded Portrait Depth";
            }

            if (!depthRaw && tryVision) {
                SPNotifyProgress(progress, 0.62f, @"Generating Vision depth map...");
                depthRaw = SPRunVisionFallbackDepth(cropped, targetW, targetH, &rawW, &rawH);
                if (depthRaw) {
                    engineUsed = coreMLError.length
                        ? [NSString stringWithFormat:@"Vision Fallback (%@)", coreMLError]
                        : @"Vision Fallback (Segmentation + Saliency)";
                }
            }

            if (!depthRaw) {
                NSString *msg = coreMLError ?: @"Unable to generate depth map.";
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO, @"", msg);
                });
                return;
            }

            SPNotifyProgress(progress, 0.78f, @"Refining 3D depth map...");
            float *depth = (rawW == targetW && rawH == targetH)
                ? depthRaw
                : SPResizeFloatDepth(depthRaw, rawW, rawH, targetW, targetH);
            if (depth != depthRaw) free(depthRaw);

            int count = targetW * targetH;
            SPNormalizeDepthBuffer(depth, count);

            if (edgeSmoothing) {
                float *smoothed = calloc((size_t)count, sizeof(float));
                float *tmp = calloc((size_t)count, sizeof(float));
                if (smoothed && tmp) {
                    SPBoxBlurSeparable(depth, smoothed, tmp, targetW, targetH, 6);
                    SPBoxBlurSeparable(smoothed, depth, tmp, targetW, targetH, 4);
                    SPNormalizeDepthBuffer(depth, count);
                }
                free(smoothed);
                free(tmp);
            }

            SPNotifyProgress(progress, 0.90f, @"Creating foreground cutout...");
            NSData *jpgData = UIImageJPEGRepresentation(cropped, 0.92f);
            BOOL wpOK = [jpgData writeToFile:[SPConfig wallpaperPath] options:NSDataWritingAtomic error:nil];
            if (wpOK) {
                [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @(0644) }
                                                 ofItemAtPath:[SPConfig wallpaperPath] error:nil];
            }
            BOOL dpOK = SPSaveDepthPNG(depth, targetW, targetH, [SPConfig depthPath]);
            BOOL fgOK = SPSaveForegroundCutout(cropped, depth, targetW, targetH,
                                               threshold, softness, invertDepth, [SPConfig foregroundPath]);
            free(depth);

            if (!wpOK || !dpOK) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO, engineUsed, @"Failed writing wallpaper or depth files.");
                });
                return;
            }

            (void)fgOK;
            NSMutableDictionary *updated = [SPConfig loadPreferences];
            updated[kSPKeyLastEngineUsed] = engineUsed;
            updated[kSPKeyLastWallpaperDate] = @([[NSDate date] timeIntervalSince1970]);
            [SPConfig savePreferences:updated];
            [SPConfig postNotification:kSPWallpaperChangedNotification];

            SPNotifyProgress(progress, 1.0f, @"Done!");
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(YES, engineUsed, nil);
            });
        }
    });
}

+ (BOOL)regenerateForegroundFromThreshold:(double)threshold softness:(double)softness {
    UIImage *wp = [UIImage imageWithContentsOfFile:[SPConfig wallpaperPath]];
    UIImage *dp = [UIImage imageWithContentsOfFile:[SPConfig depthPath]];
    if (!wp.CGImage || !dp.CGImage) return NO;

    int w = (int)CGImageGetWidth(wp.CGImage);
    int h = (int)CGImageGetHeight(wp.CGImage);
    uint8_t *gray = calloc((size_t)w * (size_t)h, 1);
    if (!gray) return NO;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(gray, w, h, 8, w, cs, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(gray); return NO; }
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), dp.CGImage);
    CGContextRelease(ctx);

    float *depth = malloc(sizeof(float) * (size_t)w * (size_t)h);
    if (!depth) { free(gray); return NO; }
    for (int i = 0; i < w * h; i++) depth[i] = gray[i] / 255.0f;
    free(gray);

    NSDictionary *prefs = [SPConfig loadPreferences];
    BOOL invertDepth = [SPConfig boolForKey:kSPKeyInvertDepth inPrefs:prefs];
    BOOL ok = SPSaveForegroundCutout(wp, depth, w, h, threshold, softness, invertDepth, [SPConfig foregroundPath]);
    free(depth);
    if (ok) {
        [SPConfig postNotification:kSPWallpaperChangedNotification];
    }
    return ok;
}

+ (void)verifyCoreMLModelWithCompletion:(void (^)(BOOL ok, NSString *message))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            if (![SPConfig hasCoreMLModel]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(NO, @"Model missing at /var/jb/var/mobile/Library/Application Support/SpatialWallpaper26/DepthAnythingV2SmallBox.mlmodelc");
                });
                return;
            }

            int exitCode = 0, sig = 0;
            NSString *line = SPRunHelperTool(@[@"--verify", [SPConfig modelPath]], &exitCode, &sig);

            if (exitCode == 0 && [line hasPrefix:@"OK|"]) {
                NSArray<NSString *> *parts = [line componentsSeparatedByString:@"|"];
                NSString *engine = parts.count > 1 ? parts[1] : @"Depth Anything V2";
                NSString *dims = parts.count > 2 ? parts[2] : @"518x518";
                NSString *dt = parts.count > 3 ? parts[3] : @"";
                NSString *mem = parts.count > 4 ? parts[4] : @"";
                NSString *msg = [NSString stringWithFormat:@"%@ succeeded in isolated helper (%@, %@, peak %@).\nSettings stayed crash-free!", engine, dims, dt, mem];
                dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, msg); });
            } else {
                NSString *msg;
                if (sig == SIGKILL) {
                    msg = @"CoreML helper was killed for low memory (signal 9). Automatic Vision fallback will be used seamlessly.";
                } else if ([line hasPrefix:@"ERR|"]) {
                    msg = [line substringFromIndex:4];
                } else {
                    msg = [NSString stringWithFormat:@"Helper failed (exit %d, sig %d): %@", exitCode, sig, line];
                }
                dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, msg); });
            }
        }
    });
}

@end
