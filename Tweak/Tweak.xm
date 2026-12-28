#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <notify.h>
#import "../Shared/SPConfig.h"
#import "../Shared/SPParallaxMetalView.h"

@interface SBLockScreenManager : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isUILocked;
@end

@interface CSCoverSheetViewController : UIViewController
@end

static NSDictionary *sPrefs = nil;
static BOOL sIsCoverSheetVisible = NO;
static BOOL sIsScreenBlanked = NO;
static BOOL sIsUILocked = YES;
static BOOL sIsPasscodeActive = NO;
static int sPrefsNotifyToken = 0;
static int sWallpaperNotifyToken = 0;
static int sLockStateNotifyToken = 0;
static int sBlankedNotifyToken = 0;

static __weak UIViewController *sCoverSheetVC = nil;
static SPParallaxMetalView *sBGView = nil;
static SPParallaxMetalView *sFGView = nil;

static BOOL SPQueryUILocked(void) {
    Class mgrCls = objc_getClass("SBLockScreenManager");
    if (!mgrCls) return sIsUILocked;
    SEL sharedSel = @selector(sharedInstance);
    if (![mgrCls respondsToSelector:sharedSel]) return sIsUILocked;
    id mgr = ((id (*)(id, SEL))objc_msgSend)(mgrCls, sharedSel);
    SEL lockedSel = @selector(isUILocked);
    if (mgr && [mgr respondsToSelector:lockedSel]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, lockedSel);
    }
    return sIsUILocked;
}

static BOOL SPShouldRenderNow(void) {
    if (!sPrefs) sPrefs = [SPConfig loadPreferences];
    if (![SPConfig boolForKey:kSPKeyEnabled inPrefs:sPrefs]) return NO;
    if (![SPConfig hasWallpaperAssets]) return NO;
    if (sIsScreenBlanked) return NO;
    if (!sIsCoverSheetVisible) return NO;
    if ([SPConfig boolForKey:kSPKeyPauseInLowPowerMode inPrefs:sPrefs] &&
        [NSProcessInfo processInfo].isLowPowerModeEnabled) {
        return NO;
    }
    BOOL applyInNC = [SPConfig boolForKey:kSPKeyApplyInNC inPrefs:sPrefs];
    BOOL locked = SPQueryUILocked();
    sIsUILocked = locked;
    if (!locked && !applyInNC) return NO;
    return YES;
}

static UIView *SPFindDescendantOfClasses(UIView *root, NSArray<NSString *> *classNames, int depth) {
    if (!root || depth > 14) return nil;
    NSString *clsName = NSStringFromClass([root class]);
    for (NSString *target in classNames) {
        if ([clsName isEqualToString:target]) return root;
    }
    for (UIView *sub in root.subviews) {
        UIView *found = SPFindDescendantOfClasses(sub, classNames, depth + 1);
        if (found) return found;
    }
    return nil;
}

static BOOL SPDetectPasscodeVisible(UIView *root) {
    if (!root) return NO;
    UIView *passcode = SPFindDescendantOfClasses(root, @[
        @"CSPasscodeBackgroundView",
        @"SBUIPasscodeLockViewSimpleFixedDigitKeypad",
        @"SBUIPasscodeLockViewWithKeypad",
        @"SBUIPasscodeLockViewLongNumericKeypad"
    ], 0);
    if (!passcode || passcode.hidden || passcode.alpha <= 0.05) return NO;
    UIView *cur = passcode;
    while (cur && cur != root) {
        if (cur.hidden || cur.alpha <= 0.05) return NO;
        cur = cur.superview;
    }
    return YES;
}

static void SPUpdateLayerFrames(void) {
    UIView *csView = sCoverSheetVC.viewIfLoaded;
    if (!csView) return;

    if (sBGView && sBGView.superview == csView) {
        sBGView.frame = csView.bounds;
    }

    if (sFGView && sFGView.superview) {
        CGRect mapped = [csView convertRect:csView.bounds toView:sFGView.superview];
        sFGView.frame = mapped;
    }
}

static void SPEnsureViewsMounted(void) {
    UIView *csView = sCoverSheetVC.viewIfLoaded;
    if (!csView) return;

    if (!sBGView) {
        sBGView = [[SPParallaxMetalView alloc] initWithFrame:csView.bounds foregroundOnly:NO];
        sBGView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        sBGView.userInteractionEnabled = NO;
        [sBGView applyPreferences:sPrefs];
        [sBGView reloadAssetsFromDisk];
    }

    if (sBGView.superview != csView) {
        sBGView.frame = csView.bounds;
        [csView insertSubview:sBGView atIndex:0];
    } else if (csView.subviews.firstObject != sBGView) {
        [csView sendSubviewToBack:sBGView];
    }

    BOOL clockDepth = [SPConfig boolForKey:kSPKeyClockDepthEnabled inPrefs:sPrefs] &&
                      [SPConfig hasWallpaperAssets];
    if (clockDepth) {
        UIView *clockView = SPFindDescendantOfClasses(csView, @[
            @"CSProminentDisplayView",
            @"CSProminentTimeView",
            @"SBFLockScreenDateView"
        ], 0);

        if (clockView && clockView.superview) {
            UIView *clockParent = clockView.superview;
            if (!sFGView) {
                sFGView = [[SPParallaxMetalView alloc] initWithFrame:csView.bounds foregroundOnly:YES];
                sFGView.userInteractionEnabled = NO;
                [sFGView applyPreferences:sPrefs];
                [sFGView reloadAssetsFromDisk];
            }
            if (sFGView.superview != clockParent) {
                [sFGView removeFromSuperview];
                [clockParent insertSubview:sFGView aboveSubview:clockView];
            }
            sFGView.frame = [csView convertRect:csView.bounds toView:clockParent];
        }
    } else if (sFGView) {
        [sFGView stopRendering];
        [sFGView removeFromSuperview];
        sFGView = nil;
    }

    SPUpdateLayerFrames();
}

static void SPUpdatePlaybackState(BOOL recenter) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ SPUpdatePlaybackState(recenter); });
        return;
    }

    if (!sPrefs) sPrefs = [SPConfig loadPreferences];
    BOOL active = SPShouldRenderNow();

    if (!active) {
        [sBGView stopRendering];
        [sFGView stopRendering];
        BOOL enabled = [SPConfig boolForKey:kSPKeyEnabled inPrefs:sPrefs] && [SPConfig hasWallpaperAssets];
        if (!enabled) {
            [sBGView removeFromSuperview];
            sBGView = nil;
            [sFGView removeFromSuperview];
            sFGView = nil;
        } else {
            sBGView.hidden = YES;
            sFGView.hidden = YES;
        }
        return;
    }

    SPEnsureViewsMounted();
    if (!sBGView.hasLoadedTextures) {
        [sBGView reloadAssetsFromDisk];
    }

    sBGView.hidden = NO;
    sBGView.alpha = 1.0;
    if (recenter) [sBGView recenter];
    [sBGView startRendering];

    UIView *csView = sCoverSheetVC.viewIfLoaded;
    BOOL showFG = sFGView != nil &&
                  [SPConfig boolForKey:kSPKeyClockDepthEnabled inPrefs:sPrefs] &&
                  [SPConfig hasWallpaperAssets] &&
                  !sIsPasscodeActive &&
                  !SPDetectPasscodeVisible(csView);
    if (showFG) {
        if (!sFGView.hasLoadedTextures) {
            [sFGView reloadAssetsFromDisk];
        }
        sFGView.hidden = NO;
        sFGView.alpha = 1.0;
        [sFGView startRendering];
    } else if (sFGView) {
        [sFGView stopRendering];
        sFGView.hidden = YES;
    }
}

static void SPReloadPrefs(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        sPrefs = [SPConfig loadPreferences];
        [sBGView applyPreferences:sPrefs];
        [sFGView applyPreferences:sPrefs];
        SPUpdatePlaybackState(NO);
    });
}

static void SPReloadWallpaperAssets(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        sPrefs = [SPConfig loadPreferences];
        if (sBGView) {
            [sBGView applyPreferences:sPrefs];
            [sBGView reloadAssetsFromDisk];
        }
        if (sFGView) {
            [sFGView applyPreferences:sPrefs];
            [sFGView reloadAssetsFromDisk];
        }
        SPUpdatePlaybackState(YES);
    });
}

%hook CSCoverSheetViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    sCoverSheetVC = self;
    sIsCoverSheetVisible = YES;
    SPUpdatePlaybackState(YES);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    sCoverSheetVC = self;
    sIsCoverSheetVisible = YES;
    SPUpdatePlaybackState(NO);
}

- (void)viewDidLayoutSubviews {
    %orig;
    if (sCoverSheetVC == self && sIsCoverSheetVisible) {
        if (SPShouldRenderNow() && !sFGView &&
            [SPConfig boolForKey:kSPKeyClockDepthEnabled inPrefs:sPrefs] &&
            [SPConfig hasWallpaperAssets]) {
            SPEnsureViewsMounted();
            SPUpdatePlaybackState(NO);
        } else {
            SPUpdateLayerFrames();
        }
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    if (sCoverSheetVC == self) {
        sIsCoverSheetVisible = NO;
        SPUpdatePlaybackState(NO);
    }
}

%end

// Hide foreground cutout gracefully while passcode screen is showing
%hook CSPasscodeViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    sIsPasscodeActive = YES;
    if (sFGView) {
        [sFGView stopRendering];
        [UIView animateWithDuration:0.15 animations:^{
            sFGView.alpha = 0.0;
        } completion:^(BOOL finished) {
            if (sIsPasscodeActive) sFGView.hidden = YES;
        }];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    sIsPasscodeActive = NO;
    SPUpdatePlaybackState(NO);
}

%end

%ctor {
    sPrefs = [SPConfig loadPreferences];

    // Observe preference & asset changes
    notify_register_dispatch(kSPPrefsChangedNotification.UTF8String, &sPrefsNotifyToken,
                             dispatch_get_main_queue(), ^(int token) {
        SPReloadPrefs();
    });

    notify_register_dispatch(kSPWallpaperChangedNotification.UTF8String, &sWallpaperNotifyToken,
                             dispatch_get_main_queue(), ^(int token) {
        SPReloadWallpaperAssets();
    });

    notify_register_dispatch("com.apple.springboard.lockstate", &sLockStateNotifyToken,
                             dispatch_get_main_queue(), ^(int token) {
        uint64_t state = 0;
        notify_get_state(token, &state);
        sIsUILocked = (state != 0);
        SPUpdatePlaybackState(sIsUILocked);
    });

    notify_register_dispatch("com.apple.springboard.hasBlankedScreen", &sBlankedNotifyToken,
                             dispatch_get_main_queue(), ^(int token) {
        uint64_t state = 0;
        notify_get_state(token, &state);
        sIsScreenBlanked = (state != 0);
        SPUpdatePlaybackState(!sIsScreenBlanked);
    });

    [[NSNotificationCenter defaultCenter] addObserverForName:NSProcessInfoPowerStateDidChangeNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        SPUpdatePlaybackState(NO);
    }];

    %init;
}
