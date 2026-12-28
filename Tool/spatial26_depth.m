#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import <math.h>
#import <mach/mach.h>

static const int kSPCoreMLInputSize = 518;
static NSString * const kSPDefaultModelPath = @"/var/jb/var/mobile/Library/Application Support/SpatialWallpaper26/DepthAnythingV2SmallBox.mlmodelc";

static double spFootprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        return (double)info.phys_footprint / (1024.0 * 1024.0);
    }
    return 0.0;
}

static CVPixelBufferRef spCreateBGRAPixelBuffer(UIImage *image, int width, int height) {
    NSDictionary *attrs = @{
        (id)kCVPixelBufferCGImageCompatibilityKey : @YES,
        (id)kCVPixelBufferCGBitmapContextCompatibilityKey : @YES,
    };
    CVPixelBufferRef pb = NULL;
    CVReturn st = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                      kCVPixelFormatType_32BGRA,
                                      (__bridge CFDictionaryRef)attrs, &pb);
    if (st != kCVReturnSuccess || !pb) return NULL;

    CVPixelBufferLockBaseAddress(pb, 0);
    void *base = CVPixelBufferGetBaseAddress(pb);
    size_t bpr = CVPixelBufferGetBytesPerRow(pb);
    if (!image || !image.CGImage) {
        memset(base, 128, bpr * (size_t)height);
    } else {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(base, width, height, 8, bpr, cs,
                                                 kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
        CGColorSpaceRelease(cs);
        if (ctx) {
            CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
            CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), image.CGImage);
            CGContextRelease(ctx);
        }
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    return pb;
}

static BOOL spWriteDepthPNG(CVPixelBufferRef pb, NSString *outPath, int *outW, int *outH) {
    if (!pb) return NO;
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    int w = (int)CVPixelBufferGetWidth(pb);
    int h = (int)CVPixelBufferGetHeight(pb);
    size_t bpr = CVPixelBufferGetBytesPerRow(pb);
    OSType fmt = CVPixelBufferGetPixelFormatType(pb);
    uint8_t *base = CVPixelBufferGetBaseAddress(pb);
    if (!base || w <= 0 || h <= 0) {
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        return NO;
    }

    int count = w * h;
    float *vals = calloc((size_t)count, sizeof(float));
    if (!vals) {
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        return NO;
    }

    if (fmt == kCVPixelFormatType_32BGRA) {
        for (int y = 0; y < h; y++) {
            const uint8_t *row = base + y * bpr;
            for (int x = 0; x < w; x++) {
                float b = row[x * 4 + 0], g = row[x * 4 + 1], r = row[x * 4 + 2];
                vals[y * w + x] = (r + g + b) / (3.0f * 255.0f);
            }
        }
    } else if (fmt == kCVPixelFormatType_32ARGB) {
        for (int y = 0; y < h; y++) {
            const uint8_t *row = base + y * bpr;
            for (int x = 0; x < w; x++) {
                float r = row[x * 4 + 1], g = row[x * 4 + 2], b = row[x * 4 + 3];
                vals[y * w + x] = (r + g + b) / (3.0f * 255.0f);
            }
        }
    } else if (fmt == kCVPixelFormatType_OneComponent32Float || fmt == kCVPixelFormatType_DepthFloat32) {
        for (int y = 0; y < h; y++) {
            memcpy(vals + y * w, base + y * bpr, sizeof(float) * (size_t)w);
        }
    } else if (fmt == kCVPixelFormatType_OneComponent8) {
        for (int y = 0; y < h; y++) {
            const uint8_t *row = base + y * bpr;
            for (int x = 0; x < w; x++) vals[y * w + x] = row[x] / 255.0f;
        }
    } else {
        CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
        CIImage *ci = [CIImage imageWithCVPixelBuffer:pb];
        CIContext *ciCtx = [CIContext contextWithOptions:nil];
        CGImageRef cg = [ciCtx createCGImage:ci fromRect:ci.extent];
        if (!cg) { free(vals); return NO; }
        uint8_t *gray = calloc((size_t)count, 1);
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(gray, w, h, 8, w, cs, (CGBitmapInfo)kCGImageAlphaNone);
        CGColorSpaceRelease(cs);
        if (ctx) {
            CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
            CGContextRelease(ctx);
            for (int i = 0; i < count; i++) vals[i] = gray[i] / 255.0f;
        }
        free(gray);
        CGImageRelease(cg);
        goto normalize_and_save;
    }
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);

normalize_and_save: {
    // Print raw min/max/avg so we can verify polarity cleanly during tests
    float rmin = 1e9f, rmax = -1e9f;
    for (int i = 0; i < count; i++) {
        if (vals[i] < rmin) rmin = vals[i];
        if (vals[i] > rmax) rmax = vals[i];
    }
    float span = MAX(rmax - rmin, 1e-5f);
    uint8_t *bytes = malloc((size_t)count);
    if (!bytes) { free(vals); return NO; }
    for (int i = 0; i < count; i++) {
        float v = (vals[i] - rmin) / span;
        bytes[i] = (uint8_t)llroundf(fminf(fmaxf(v, 0.0f), 1.0f) * 255.0f);
    }
    free(vals);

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
    BOOL ok = [png writeToFile:outPath options:NSDataWritingAtomic error:nil];
    if (ok) {
        [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @(0644) } ofItemAtPath:outPath error:nil];
    }
    if (outW) *outW = w;
    if (outH) *outH = h;
    return ok;
}
}

int main(int argc, char **argv) {
    @autoreleasepool {
        BOOL verifyOnly = NO;
        NSString *inputPath = nil;
        NSString *outputPath = nil;
        NSString *modelPath = kSPDefaultModelPath;

        if (argc >= 2 && strcmp(argv[1], "--verify") == 0) {
            verifyOnly = YES;
            if (argc >= 3) modelPath = [NSString stringWithUTF8String:argv[2]];
        } else if (argc >= 3) {
            inputPath = [NSString stringWithUTF8String:argv[1]];
            outputPath = [NSString stringWithUTF8String:argv[2]];
            if (argc >= 4) modelPath = [NSString stringWithUTF8String:argv[3]];
        } else {
            fprintf(stdout, "ERR|Usage: spatial26-depth --verify [modelPath] | <inputImage> <outputDepthPNG> [modelPath]\n");
            return 64;
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:[modelPath stringByAppendingPathComponent:@"metadata.json"]]) {
            fprintf(stdout, "ERR|CoreML model missing at %s\n", modelPath.UTF8String);
            return 2;
        }

        UIImage *img = nil;
        if (!verifyOnly) {
            img = [UIImage imageWithContentsOfFile:inputPath];
            if (!img) {
                fprintf(stdout, "ERR|Could not load input image %s\n", inputPath.UTF8String);
                return 3;
            }
        }

        CVPixelBufferRef inputPB = spCreateBGRAPixelBuffer(img, kSPCoreMLInputSize, kSPCoreMLInputSize);
        if (!inputPB) {
            fprintf(stdout, "ERR|Failed to allocate 518x518 pixel buffer\n");
            return 4;
        }

        NSTimeInterval t0 = CFAbsoluteTimeGetCurrent();
        NSError *err = nil;
        MLModelConfiguration *cfg = [[MLModelConfiguration alloc] init];
        // Verified optimal on A11 iPhone X (iOS 16.1): avoids ANE compiler memory spike while matching All speed
        cfg.computeUnits = MLComputeUnitsCPUAndGPU;

        MLModel *model = [MLModel modelWithContentsOfURL:[NSURL fileURLWithPath:modelPath]
                                           configuration:cfg
                                                   error:&err];
        if (!model || err) {
            // One safe retry on CPUOnly
            cfg.computeUnits = MLComputeUnitsCPUOnly;
            err = nil;
            model = [MLModel modelWithContentsOfURL:[NSURL fileURLWithPath:modelPath]
                                      configuration:cfg
                                              error:&err];
        }
        if (!model || err) {
            CVPixelBufferRelease(inputPB);
            fprintf(stdout, "ERR|Model load failed: %s\n", err.localizedDescription.UTF8String ?: "unknown");
            return 5;
        }

        NSString *engine = (cfg.computeUnits == MLComputeUnitsCPUOnly)
            ? @"Depth Anything V2 (CPU)"
            : @"Depth Anything V2 (CPU+GPU)";
        NSString *inName = model.modelDescription.inputDescriptionsByName.allKeys.firstObject ?: @"colorImage";
        NSString *outName = model.modelDescription.outputDescriptionsByName.allKeys.firstObject ?: @"depthOutput";

        MLFeatureValue *inVal = [MLFeatureValue featureValueWithPixelBuffer:inputPB];
        MLDictionaryFeatureProvider *provider = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{ inName : inVal } error:&err];
        if (!provider || err) {
            CVPixelBufferRelease(inputPB);
            fprintf(stdout, "ERR|Feature input error: %s\n", err.localizedDescription.UTF8String ?: "unknown");
            return 6;
        }

        id<MLFeatureProvider> result = [model predictionFromFeatures:provider error:&err];
        CVPixelBufferRelease(inputPB);
        if (!result || err) {
            fprintf(stdout, "ERR|Inference failed: %s\n", err.localizedDescription.UTF8String ?: "unknown");
            return 7;
        }

        CVPixelBufferRef outPB = [result featureValueForName:outName].imageBufferValue;
        if (!outPB) {
            fprintf(stdout, "ERR|Missing image buffer output\n");
            return 8;
        }

        int outW = (int)CVPixelBufferGetWidth(outPB);
        int outH = (int)CVPixelBufferGetHeight(outPB);

        if (!verifyOnly) {
            if (!spWriteDepthPNG(outPB, outputPath, &outW, &outH)) {
                fprintf(stdout, "ERR|Failed to write output depth PNG\n");
                return 9;
            }
        }

        NSTimeInterval dt = CFAbsoluteTimeGetCurrent() - t0;
        fprintf(stdout, "OK|%s|%dx%d|%.2fs|%.0fMB\n", engine.UTF8String, outW, outH, dt, spFootprintMB());
        fflush(stdout);
        return 0;
    }
}
