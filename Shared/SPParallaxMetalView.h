#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface SPMotionHub : NSObject

+ (instancetype)sharedHub;
- (void)addConsumer:(id)consumer;
- (void)removeConsumer:(id)consumer;
- (void)recenter;

// Current smoothed normalized tilt vector in [-1, 1]
@property (nonatomic, readonly) CGPoint currentTilt;
@property (nonatomic, readonly) BOOL isRunning;

- (void)applyConfig:(NSDictionary *)prefs;

@end

@interface SPParallaxMetalView : UIView

// YES renders only foreground.png with transparent background (for Clock Depth overlay).
@property (nonatomic, assign) BOOL foregroundOnly;

// Show colorized depth map instead of wallpaper (for Live Preview).
@property (nonatomic, assign) BOOL showDepthPreview;

// Override gyro tilt with manual normalized point [-1, 1] (for Live Preview touch drag).
@property (nonatomic, assign) BOOL manualTiltActive;
@property (nonatomic, assign) CGPoint manualTilt;

// Live tuning overrides (optional; otherwise read from prefs).
@property (nonatomic, assign) float strength;
@property (nonatomic, assign) float overscanZoom;
@property (nonatomic, assign) float focusPlane;
@property (nonatomic, assign) float perspectiveTilt;
@property (nonatomic, assign) float maskThreshold;
@property (nonatomic, assign) float maskSoftness;
@property (nonatomic, assign) BOOL parallaxLighting;
@property (nonatomic, assign) BOOL invertDepth;

@property (nonatomic, readonly) BOOL hasLoadedTextures;

- (instancetype)initWithFrame:(CGRect)frame foregroundOnly:(BOOL)foregroundOnly;

- (void)applyPreferences:(NSDictionary *)prefs;
- (BOOL)reloadAssetsFromDisk;
- (void)setWallpaperImage:(nullable UIImage *)wallpaper
               depthImage:(nullable UIImage *)depth
          foregroundImage:(nullable UIImage *)foreground;
- (void)clearAssets;

- (void)startRendering;
- (void)stopRendering;
- (void)recenter;

@end

NS_ASSUME_NONNULL_END
