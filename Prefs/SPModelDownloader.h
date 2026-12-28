#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const kSPModelDownloadURL;

typedef void (^SPModelProgressBlock)(float progress, NSString *status);
typedef void (^SPModelCompletionBlock)(BOOL success, NSString *message);

@interface SPModelDownloader : NSObject

+ (instancetype)sharedDownloader;
@property (nonatomic, readonly) BOOL isDownloading;

- (void)downloadAndInstallWithProgress:(SPModelProgressBlock)progress
                            completion:(SPModelCompletionBlock)completion;
- (void)cancelDownload;

// Pure-zlib ZIP extractor (handles stored & deflate entries from Central Directory)
+ (BOOL)extractZipAtPath:(NSString *)zipPath toDirectory:(NSString *)destDir error:(NSError **)outError;

@end

NS_ASSUME_NONNULL_END
