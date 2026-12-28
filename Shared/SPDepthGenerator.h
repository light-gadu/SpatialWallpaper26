#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^SPDepthProgressBlock)(float progress, NSString *status);
typedef void (^SPDepthCompletionBlock)(BOOL success, NSString *engineUsed, NSString * _Nullable errorMessage);

@interface SPDepthGenerator : NSObject

+ (void)generateAssetsFromImage:(UIImage *)image
                   originalData:(nullable NSData *)originalData
                       progress:(nullable SPDepthProgressBlock)progress
                     completion:(SPDepthCompletionBlock)completion;

// Instantly rebuilds foreground.png from existing wallpaper.jpg + depth.png
+ (BOOL)regenerateForegroundFromThreshold:(double)threshold softness:(double)softness;

// Smoke-tests loading the CoreML model on the current device (iOS 16+)
+ (void)verifyCoreMLModelWithCompletion:(void (^)(BOOL ok, NSString *message))completion;

@end

NS_ASSUME_NONNULL_END
