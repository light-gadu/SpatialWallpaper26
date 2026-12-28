#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const kSPPrefsDomain;
extern NSString * const kSPPrefsChangedNotification;
extern NSString * const kSPWallpaperChangedNotification;
extern NSString * const kSPModelChangedNotification;

extern NSString * const kSPKeyEnabled;
extern NSString * const kSPKeyApplyInNC;
extern NSString * const kSPKeyStrength;
extern NSString * const kSPKeyTiltSensitivity;
extern NSString * const kSPKeyOverscanZoom;
extern NSString * const kSPKeyFocusPlane;
extern NSString * const kSPKeyInvertX;
extern NSString * const kSPKeyInvertY;
extern NSString * const kSPKeyInvertDepth;
extern NSString * const kSPKeyAutoRecenter;
extern NSString * const kSPKeySmoothingAlpha;
extern NSString * const kSPKeyParallaxLighting;
extern NSString * const kSPKeyPerspectiveTilt;
extern NSString * const kSPKeyClockDepthEnabled;
extern NSString * const kSPKeyDepthMaskThreshold;
extern NSString * const kSPKeyDepthMaskSoftness;
extern NSString * const kSPKeyEdgeSmoothing;
extern NSString * const kSPKeyPauseInLowPowerMode;
extern NSString * const kSPKeyPreferredBackend;
extern NSString * const kSPKeyLastEngineUsed;
extern NSString * const kSPKeyLastWallpaperDate;

@interface SPConfig : NSObject

+ (NSString *)prefsPath;
+ (NSString *)supportDirectory;
+ (NSString *)wallpaperPath;
+ (NSString *)depthPath;
+ (NSString *)foregroundPath;
+ (NSString *)modelPath;
+ (BOOL)ensureSupportDirectoryExists;

+ (NSDictionary<NSString *, id> *)defaultValues;
+ (NSMutableDictionary<NSString *, id> *)loadPreferences;
+ (BOOL)savePreferences:(NSDictionary<NSString *, id> *)prefs;
+ (void)setValue:(nullable id)value forKey:(NSString *)key notify:(BOOL)notify;
+ (void)resetPreferences;

+ (BOOL)boolForKey:(NSString *)key inPrefs:(NSDictionary *)prefs;
+ (double)doubleForKey:(NSString *)key inPrefs:(NSDictionary *)prefs;
+ (NSString *)stringForKey:(NSString *)key inPrefs:(NSDictionary *)prefs;

+ (BOOL)hasWallpaperAssets;
+ (BOOL)hasForegroundAsset;
+ (BOOL)hasCoreMLModel;
+ (unsigned long long)coreMLModelSizeBytes;
+ (void)clearWallpaperAssets;

+ (void)postNotification:(NSString *)name;

@end

NS_ASSUME_NONNULL_END
