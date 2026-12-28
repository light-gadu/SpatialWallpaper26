#import "SPConfig.h"
#import <CoreFoundation/CoreFoundation.h>
#include <notify.h>

NSString * const kSPPrefsDomain = @"com.light.spatialwallpaper26";
NSString * const kSPPrefsChangedNotification = @"com.light.spatialwallpaper26/prefsChanged";
NSString * const kSPWallpaperChangedNotification = @"com.light.spatialwallpaper26/wallpaperChanged";
NSString * const kSPModelChangedNotification = @"com.light.spatialwallpaper26/modelChanged";

NSString * const kSPKeyEnabled = @"Enabled";
NSString * const kSPKeyApplyInNC = @"ApplyInNC";
NSString * const kSPKeyStrength = @"Strength";
NSString * const kSPKeyTiltSensitivity = @"TiltSensitivity";
NSString * const kSPKeyOverscanZoom = @"OverscanZoom";
NSString * const kSPKeyFocusPlane = @"FocusPlane";
NSString * const kSPKeyInvertX = @"InvertX";
NSString * const kSPKeyInvertY = @"InvertY";
NSString * const kSPKeyInvertDepth = @"InvertDepth";
NSString * const kSPKeyAutoRecenter = @"AutoRecenter";
NSString * const kSPKeySmoothingAlpha = @"SmoothingAlpha";
NSString * const kSPKeyParallaxLighting = @"ParallaxLighting";
NSString * const kSPKeyPerspectiveTilt = @"PerspectiveTilt";
NSString * const kSPKeyClockDepthEnabled = @"ClockDepthEnabled";
NSString * const kSPKeyDepthMaskThreshold = @"DepthMaskThreshold";
NSString * const kSPKeyDepthMaskSoftness = @"DepthMaskSoftness";
NSString * const kSPKeyEdgeSmoothing = @"EdgeSmoothing";
NSString * const kSPKeyPauseInLowPowerMode = @"PauseInLowPowerMode";
NSString * const kSPKeyPreferredBackend = @"PreferredBackend";
NSString * const kSPKeyLastEngineUsed = @"LastEngineUsed";
NSString * const kSPKeyLastWallpaperDate = @"LastWallpaperDate";

static NSString *SPRootlessPrefix(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:@"/var/jb/var/mobile/Library/Preferences"]) {
        return @"/var/jb";
    }
    return @"";
}

@implementation SPConfig

+ (NSString *)prefsPath {
    return [NSString stringWithFormat:@"%@/var/mobile/Library/Preferences/%@.plist",
            SPRootlessPrefix(), kSPPrefsDomain];
}

+ (NSString *)supportDirectory {
    return [NSString stringWithFormat:@"%@/var/mobile/Library/Application Support/SpatialWallpaper26",
            SPRootlessPrefix()];
}

+ (NSString *)wallpaperPath {
    return [[self supportDirectory] stringByAppendingPathComponent:@"wallpaper.jpg"];
}

+ (NSString *)depthPath {
    return [[self supportDirectory] stringByAppendingPathComponent:@"depth.png"];
}

+ (NSString *)foregroundPath {
    return [[self supportDirectory] stringByAppendingPathComponent:@"foreground.png"];
}

+ (NSString *)modelPath {
    return [[self supportDirectory] stringByAppendingPathComponent:@"DepthAnythingV2SmallBox.mlmodelc"];
}

+ (BOOL)ensureSupportDirectoryExists {
    NSString *dir = [self supportDirectory];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:dir]) return YES;
    NSError *err = nil;
    BOOL ok = [fm createDirectoryAtPath:dir
            withIntermediateDirectories:YES
                             attributes:@{ NSFilePosixPermissions : @(0755) }
                                  error:&err];
    return ok;
}

+ (NSDictionary<NSString *, id> *)defaultValues {
    return @{
        kSPKeyEnabled : @YES,
        kSPKeyApplyInNC : @NO,
        kSPKeyStrength : @(1.15),
        kSPKeyTiltSensitivity : @(1.00),
        kSPKeyOverscanZoom : @(1.10),
        kSPKeyFocusPlane : @(0.38),
        kSPKeyInvertX : @NO,
        kSPKeyInvertY : @NO,
        kSPKeyInvertDepth : @NO,
        kSPKeyAutoRecenter : @YES,
        kSPKeySmoothingAlpha : @(0.14),
        kSPKeyParallaxLighting : @YES,
        kSPKeyPerspectiveTilt : @(0.45),
        kSPKeyClockDepthEnabled : @YES,
        kSPKeyDepthMaskThreshold : @(0.58),
        kSPKeyDepthMaskSoftness : @(0.09),
        kSPKeyEdgeSmoothing : @YES,
        kSPKeyPauseInLowPowerMode : @YES,
        kSPKeyPreferredBackend : @"auto",
        kSPKeyLastEngineUsed : @"",
        kSPKeyLastWallpaperDate : @(0.0),
    };
}

+ (NSMutableDictionary<NSString *, id> *)loadPreferences {
    NSMutableDictionary *merged = [[self defaultValues] mutableCopy];

    // Layer 1: CFPreferences (works outside strict sandboxes)
    CFArrayRef keys = CFPreferencesCopyKeyList((__bridge CFStringRef)kSPPrefsDomain,
                                               kCFPreferencesCurrentUser,
                                               kCFPreferencesAnyHost);
    if (keys) {
        CFDictionaryRef cfDict = CFPreferencesCopyMultiple(keys,
                                                           (__bridge CFStringRef)kSPPrefsDomain,
                                                           kCFPreferencesCurrentUser,
                                                           kCFPreferencesAnyHost);
        if (cfDict) {
            [merged addEntriesFromDictionary:(__bridge NSDictionary *)cfDict];
            CFRelease(cfDict);
        }
        CFRelease(keys);
    }

    // Layer 2: Direct rootless plist read (authoritative on Dopamine rootless)
    NSString *path = [self prefsPath];
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:path];
    if ([disk isKindOfClass:[NSDictionary class]]) {
        [merged addEntriesFromDictionary:disk];
    }

    return merged;
}

+ (BOOL)savePreferences:(NSDictionary<NSString *, id> *)prefs {
    if (!prefs) return NO;
    NSString *path = [self prefsPath];
    NSString *parent = [path stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:parent]) {
        [fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:nil];
    }

    NSError *err = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:prefs
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:&err];
    BOOL ok = NO;
    if (data && !err) {
        ok = [data writeToFile:path options:NSDataWritingAtomic error:&err];
        if (ok) {
            [fm setAttributes:@{ NSFilePosixPermissions : @(0644) } ofItemAtPath:path error:nil];
        }
    }

    // Mirror to CFPreferences for PreferenceLoader cells
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)prefs,
                             NULL,
                             (__bridge CFStringRef)kSPPrefsDomain,
                             kCFPreferencesCurrentUser,
                             kCFPreferencesAnyHost);
    CFPreferencesSynchronize((__bridge CFStringRef)kSPPrefsDomain,
                             kCFPreferencesCurrentUser,
                             kCFPreferencesAnyHost);
    return ok;
}

+ (void)setValue:(id)value forKey:(NSString *)key notify:(BOOL)notify {
    if (!key) return;
    NSMutableDictionary *prefs = [self loadPreferences];
    if (value) {
        prefs[key] = value;
    } else {
        id def = [self defaultValues][key];
        if (def) prefs[key] = def;
        else [prefs removeObjectForKey:key];
    }
    [self savePreferences:prefs];
    if (notify) {
        [self postNotification:kSPPrefsChangedNotification];
    }
}

+ (void)resetPreferences {
    NSMutableDictionary *defaults = [[self defaultValues] mutableCopy];
    NSDictionary *current = [self loadPreferences];
    if (current[kSPKeyLastEngineUsed]) defaults[kSPKeyLastEngineUsed] = current[kSPKeyLastEngineUsed];
    if (current[kSPKeyLastWallpaperDate]) defaults[kSPKeyLastWallpaperDate] = current[kSPKeyLastWallpaperDate];
    [self savePreferences:defaults];
    [self postNotification:kSPPrefsChangedNotification];
}

+ (BOOL)boolForKey:(NSString *)key inPrefs:(NSDictionary *)prefs {
    id val = prefs[key] ?: [self defaultValues][key];
    return [val respondsToSelector:@selector(boolValue)] ? [val boolValue] : NO;
}

+ (double)doubleForKey:(NSString *)key inPrefs:(NSDictionary *)prefs {
    id val = prefs[key] ?: [self defaultValues][key];
    return [val respondsToSelector:@selector(doubleValue)] ? [val doubleValue] : 0.0;
}

+ (NSString *)stringForKey:(NSString *)key inPrefs:(NSDictionary *)prefs {
    id val = prefs[key] ?: [self defaultValues][key];
    return [val isKindOfClass:[NSString class]] ? val : @"";
}

+ (BOOL)hasWallpaperAssets {
    NSFileManager *fm = [NSFileManager defaultManager];
    return [fm fileExistsAtPath:[self wallpaperPath]] && [fm fileExistsAtPath:[self depthPath]];
}

+ (BOOL)hasForegroundAsset {
    return [[NSFileManager defaultManager] fileExistsAtPath:[self foregroundPath]];
}

+ (BOOL)hasCoreMLModel {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = [self modelPath];
    BOOL isDir = NO;
    return [fm fileExistsAtPath:path isDirectory:&isDir] && isDir &&
           [fm fileExistsAtPath:[path stringByAppendingPathComponent:@"metadata.json"]];
}

+ (unsigned long long)coreMLModelSizeBytes {
    NSString *path = [self modelPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:path];
    unsigned long long total = 0;
    for (NSString *sub in enumerator) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:[path stringByAppendingPathComponent:sub] error:nil];
        if ([attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
            total += [attrs fileSize];
        }
    }
    return total;
}

+ (void)clearWallpaperAssets {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:[self wallpaperPath] error:nil];
    [fm removeItemAtPath:[self depthPath] error:nil];
    [fm removeItemAtPath:[self foregroundPath] error:nil];
    [self setValue:@(0.0) forKey:kSPKeyLastWallpaperDate notify:NO];
    [self setValue:@"" forKey:kSPKeyLastEngineUsed notify:NO];
    [self postNotification:kSPWallpaperChangedNotification];
}

+ (void)postNotification:(NSString *)name {
    if (!name.length) return;
    notify_post(name.UTF8String);
}

@end
