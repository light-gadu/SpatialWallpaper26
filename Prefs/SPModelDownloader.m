#import "SPModelDownloader.h"
#import "../Shared/SPConfig.h"
#include <zlib.h>
#include <stdint.h>

NSString * const kSPModelDownloadURL = @"https://github.com/light-gadu/SpatialWallpaper26/releases/download/models-v1/DepthAnythingV2SmallBox.mlmodelc.zip";

static inline uint16_t spReadU16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static inline uint32_t spReadU32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

@interface SPModelDownloader () <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSURLSessionDownloadTask *task;
@property (nonatomic, copy) SPModelProgressBlock progressBlock;
@property (nonatomic, copy) SPModelCompletionBlock completionBlock;
@property (nonatomic, assign) BOOL downloading;
@end

@implementation SPModelDownloader

+ (instancetype)sharedDownloader {
    static SPModelDownloader *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[SPModelDownloader alloc] init];
    });
    return inst;
}

- (BOOL)isDownloading {
    return self.downloading;
}

- (void)downloadAndInstallWithProgress:(SPModelProgressBlock)progress
                            completion:(SPModelCompletionBlock)completion {
    if (self.downloading) {
        if (completion) completion(NO, @"A download is already in progress.");
        return;
    }

    self.downloading = YES;
    self.progressBlock = progress;
    self.completionBlock = completion;

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    cfg.timeoutIntervalForRequest = 30.0;
    cfg.timeoutIntervalForResource = 300.0;
    self.session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];

    NSURL *url = [NSURL URLWithString:kSPModelDownloadURL];
    self.task = [self.session downloadTaskWithURL:url];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.progressBlock) self.progressBlock(0.02f, @"Connecting to GitHub...");
    });
    [self.task resume];
}

- (void)cancelDownload {
    if (self.task) {
        [self.task cancel];
        self.task = nil;
    }
    [self.session invalidateAndCancel];
    self.session = nil;
    self.downloading = NO;
}

- (void)finishWithSuccess:(BOOL)ok message:(NSString *)msg {
    SPModelCompletionBlock cb = self.completionBlock;
    self.completionBlock = nil;
    self.progressBlock = nil;
    self.task = nil;
    [self.session finishTasksAndInvalidate];
    self.session = nil;
    self.downloading = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (cb) cb(ok, msg);
    });
}

#pragma mark - NSURLSessionDownloadDelegate

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    float p = 0.05f;
    NSString *msg;
    double gotMB = (double)totalBytesWritten / (1024.0 * 1024.0);
    if (totalBytesExpectedToWrite > 0) {
        double totMB = (double)totalBytesExpectedToWrite / (1024.0 * 1024.0);
        p = (float)((double)totalBytesWritten / (double)totalBytesExpectedToWrite) * 0.85f;
        msg = [NSString stringWithFormat:@"Downloading %.1f / %.1f MB (%.0f%%)", gotMB, totMB, (gotMB / totMB) * 100.0];
    } else {
        msg = [NSString stringWithFormat:@"Downloading %.1f MB...", gotMB];
    }
    SPModelProgressBlock cb = self.progressBlock;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{ cb(p, msg); });
    }
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    NSHTTPURLResponse *http = [downloadTask.response isKindOfClass:[NSHTTPURLResponse class]]
        ? (NSHTTPURLResponse *)downloadTask.response : nil;
    if (http && (http.statusCode < 200 || http.statusCode >= 300)) {
        [self finishWithSuccess:NO message:[NSString stringWithFormat:@"Download failed (HTTP %ld).", (long)http.statusCode]];
        return;
    }

    SPModelProgressBlock pcb = self.progressBlock;
    if (pcb) {
        dispatch_async(dispatch_get_main_queue(), ^{ pcb(0.88f, @"Extracting AI model..."); });
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    [SPConfig ensureSupportDirectoryExists];
    NSString *supportDir = [SPConfig supportDirectory];
    NSString *zipCopy = [supportDir stringByAppendingPathComponent:@"_model_download.zip"];
    NSString *tmpExtract = [supportDir stringByAppendingPathComponent:@"_model_extract"];

    [fm removeItemAtPath:zipCopy error:nil];
    [fm removeItemAtPath:tmpExtract error:nil];

    NSError *err = nil;
    if (![fm moveItemAtPath:location.path toPath:zipCopy error:&err]) {
        if (![fm copyItemAtPath:location.path toPath:zipCopy error:&err]) {
            [self finishWithSuccess:NO message:(err.localizedDescription ?: @"Could not save downloaded zip.")];
            return;
        }
    }

    BOOL ok = [SPModelDownloader extractZipAtPath:zipCopy toDirectory:tmpExtract error:&err];
    [fm removeItemAtPath:zipCopy error:nil];
    if (!ok) {
        [fm removeItemAtPath:tmpExtract error:nil];
        [self finishWithSuccess:NO message:(err.localizedDescription ?: @"Failed to extract AI model zip.")];
        return;
    }

    NSString *extractedModel = [tmpExtract stringByAppendingPathComponent:@"DepthAnythingV2SmallBox.mlmodelc"];
    if (![fm fileExistsAtPath:[extractedModel stringByAppendingPathComponent:@"metadata.json"]]) {
        [fm removeItemAtPath:tmpExtract error:nil];
        [self finishWithSuccess:NO message:@"Downloaded archive is missing metadata.json."];
        return;
    }

    // Atomic swap into final path
    NSString *finalPath = [SPConfig modelPath];
    NSString *backupPath = [supportDir stringByAppendingPathComponent:@"_model_backup.mlmodelc"];
    [fm removeItemAtPath:backupPath error:nil];
    if ([fm fileExistsAtPath:finalPath]) {
        [fm moveItemAtPath:finalPath toPath:backupPath error:nil];
    }

    if (![fm moveItemAtPath:extractedModel toPath:finalPath error:&err]) {
        if ([fm fileExistsAtPath:backupPath]) {
            [fm moveItemAtPath:backupPath toPath:finalPath error:nil];
        }
        [fm removeItemAtPath:tmpExtract error:nil];
        [self finishWithSuccess:NO message:(err.localizedDescription ?: @"Failed to install extracted model.")];
        return;
    }

    [fm removeItemAtPath:backupPath error:nil];
    [fm removeItemAtPath:tmpExtract error:nil];

    // Ensure clean world-readable permissions across extracted directory
    [fm setAttributes:@{ NSFilePosixPermissions : @(0755) } ofItemAtPath:finalPath error:nil];
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:finalPath];
    for (NSString *sub in en) {
        NSString *full = [finalPath stringByAppendingPathComponent:sub];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:full isDirectory:&isDir]) {
            [fm setAttributes:@{ NSFilePosixPermissions : @(isDir ? 0755 : 0644) } ofItemAtPath:full error:nil];
        }
    }

    [SPConfig postNotification:kSPModelChangedNotification];
    double mb = (double)[SPConfig coreMLModelSizeBytes] / (1024.0 * 1024.0);
    [self finishWithSuccess:YES
                    message:[NSString stringWithFormat:@"Depth Anything V2 AI model installed (%.1f MB)!\n\nNow tap \"Pick Wallpaper & Generate 3D\" to create an iOS 26 3D Lock Screen wallpaper.", mb]];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (!error) return;
    if (error.code == NSURLErrorCancelled) {
        [self finishWithSuccess:NO message:@"Download cancelled."];
    } else {
        [self finishWithSuccess:NO message:(error.localizedDescription ?: @"Network error during download.")];
    }
}

#pragma mark - Pure-zlib ZIP Extractor

+ (BOOL)extractZipAtPath:(NSString *)zipPath toDirectory:(NSString *)destDir error:(NSError **)outError {
    FILE *fp = fopen(zipPath.UTF8String, "rb");
    if (!fp) {
        if (outError) *outError = [NSError errorWithDomain:@"SpatialWallpaper26" code:-1 userInfo:@{ NSLocalizedDescriptionKey : @"Cannot open zip file." }];
        return NO;
    }

    fseeko(fp, 0, SEEK_END);
    off_t fileSize = ftello(fp);
    if (fileSize < 22) {
        fclose(fp);
        if (outError) *outError = [NSError errorWithDomain:@"SpatialWallpaper26" code:-2 userInfo:@{ NSLocalizedDescriptionKey : @"Zip file is too small or truncated." }];
        return NO;
    }

    // Search tail for End of Central Directory signature 0x06054b50
    off_t searchLen = MIN(fileSize, (off_t)65557);
    uint8_t *tail = malloc((size_t)searchLen);
    if (!tail) { fclose(fp); return NO; }
    fseeko(fp, fileSize - searchLen, SEEK_SET);
    if (fread(tail, 1, (size_t)searchLen, fp) != (size_t)searchLen) {
        free(tail); fclose(fp); return NO;
    }

    off_t eocdIdx = -1;
    for (off_t i = searchLen - 22; i >= 0; i--) {
        if (spReadU32(tail + i) == 0x06054b50u) {
            eocdIdx = i;
            break;
        }
    }
    if (eocdIdx < 0) {
        free(tail); fclose(fp);
        if (outError) *outError = [NSError errorWithDomain:@"SpatialWallpaper26" code:-3 userInfo:@{ NSLocalizedDescriptionKey : @"Invalid zip archive (EOCD not found)." }];
        return NO;
    }

    uint16_t entryCount = spReadU16(tail + eocdIdx + 10);
    uint32_t cdSize = spReadU32(tail + eocdIdx + 12);
    uint32_t cdOffset = spReadU32(tail + eocdIdx + 16);
    free(tail);

    uint8_t *cd = malloc(cdSize);
    if (!cd) { fclose(fp); return NO; }
    fseeko(fp, (off_t)cdOffset, SEEK_SET);
    if (fread(cd, 1, cdSize, fp) != cdSize) {
        free(cd); fclose(fp);
        if (outError) *outError = [NSError errorWithDomain:@"SpatialWallpaper26" code:-4 userInfo:@{ NSLocalizedDescriptionKey : @"Failed reading zip central directory." }];
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:nil];

    BOOL success = YES;
    size_t pos = 0;
    uint8_t *inChunk = malloc(65536);
    uint8_t *outChunk = malloc(65536);

    for (uint16_t i = 0; i < entryCount && pos + 46 <= cdSize; i++) {
        if (spReadU32(cd + pos) != 0x02014b50u) { success = NO; break; }
        uint16_t method = spReadU16(cd + pos + 10);
        uint32_t compSize = spReadU32(cd + pos + 20);
        uint16_t nameLen = spReadU16(cd + pos + 28);
        uint16_t extraLen = spReadU16(cd + pos + 30);
        uint16_t commentLen = spReadU16(cd + pos + 32);
        uint32_t localOffset = spReadU32(cd + pos + 42);

        if (pos + 46 + nameLen > cdSize) { success = NO; break; }
        NSString *name = [[NSString alloc] initWithBytes:(cd + pos + 46) length:nameLen encoding:NSUTF8StringEncoding];
        pos += 46 + nameLen + extraLen + commentLen;

        if (!name.length || [name hasPrefix:@"/"] || [name rangeOfString:@".."].location != NSNotFound) {
            continue;
        }

        NSString *target = [destDir stringByAppendingPathComponent:name];
        if ([name hasSuffix:@"/"]) {
            [fm createDirectoryAtPath:target withIntermediateDirectories:YES attributes:nil error:nil];
            continue;
        }

        [fm createDirectoryAtPath:[target stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];

        // Read local header to skip variable name/extra fields
        uint8_t lh[30];
        fseeko(fp, (off_t)localOffset, SEEK_SET);
        if (fread(lh, 1, 30, fp) != 30 || spReadU32(lh) != 0x04034b50u) { success = NO; break; }
        uint16_t lhName = spReadU16(lh + 26);
        uint16_t lhExtra = spReadU16(lh + 28);
        fseeko(fp, (off_t)localOffset + 30 + lhName + lhExtra, SEEK_SET);

        FILE *outFP = fopen(target.UTF8String, "wb");
        if (!outFP) { success = NO; break; }

        if (method == 0) {
            // Stored
            uint32_t rem = compSize;
            while (rem > 0) {
                size_t toRead = MIN((size_t)rem, 65536);
                size_t got = fread(inChunk, 1, toRead, fp);
                if (got == 0) { success = NO; break; }
                if (fwrite(inChunk, 1, got, outFP) != got) { success = NO; break; }
                rem -= (uint32_t)got;
            }
        } else if (method == 8) {
            // Deflate (raw)
            z_stream zs;
            memset(&zs, 0, sizeof(zs));
            if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
                fclose(outFP); success = NO; break;
            }
            uint32_t rem = compSize;
            int zret = Z_OK;
            while (rem > 0 || zret == Z_OK) {
                if (zs.avail_in == 0 && rem > 0) {
                    size_t toRead = MIN((size_t)rem, 65536);
                    size_t got = fread(inChunk, 1, toRead, fp);
                    if (got == 0) break;
                    zs.next_in = inChunk;
                    zs.avail_in = (uInt)got;
                    rem -= (uint32_t)got;
                }
                zs.next_out = outChunk;
                zs.avail_out = 65536;
                zret = inflate(&zs, Z_NO_FLUSH);
                size_t have = 65536 - zs.avail_out;
                if (have > 0 && fwrite(outChunk, 1, have, outFP) != have) {
                    zret = Z_ERRNO;
                    break;
                }
                if (zret == Z_STREAM_END) break;
                if (zret != Z_OK) break;
            }
            inflateEnd(&zs);
            if (zret != Z_STREAM_END) success = NO;
        } else {
            success = NO;
        }

        fclose(outFP);
        if (!success) break;
    }

    free(inChunk);
    free(outChunk);
    free(cd);
    fclose(fp);

    if (!success && outError) {
        *outError = [NSError errorWithDomain:@"SpatialWallpaper26" code:-5 userInfo:@{ NSLocalizedDescriptionKey : @"Corrupt or unsupported zip entry." }];
    }
    return success;
}

@end
