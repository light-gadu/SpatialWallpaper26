#import "SPPrefsRootListController.h"
#import "SPPreviewViewController.h"
#import "../Shared/SPConfig.h"
#import "../Shared/SPDepthGenerator.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface SPPrefsRootListController () <PHPickerViewControllerDelegate>
@property (nonatomic, strong) UIAlertController *progressAlert;
@property (nonatomic, strong) UIProgressView *progressBar;
@end

@implementation SPPrefsRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"SpatialWallpaper26";
    [self refreshStatusLabels];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshStatusLabels];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return [super readPreferenceValue:specifier];
    NSDictionary *prefs = [SPConfig loadPreferences];
    id val = prefs[key];
    if (val != nil) return val;
    return [specifier propertyForKey:@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) {
        [super setPreferenceValue:value specifier:specifier];
        return;
    }
    [SPConfig setValue:value forKey:key notify:YES];
}

- (void)refreshStatusLabels {
    NSDictionary *prefs = [SPConfig loadPreferences];
    BOOL hasModel = [SPConfig hasCoreMLModel];
    NSString *modelText;
    if (hasModel) {
        double mb = (double)[SPConfig coreMLModelSizeBytes] / (1024.0 * 1024.0);
        modelText = [NSString stringWithFormat:@"Installed (%.1f MB)", mb];
    } else {
        modelText = @"Missing (Vision fallback active)";
    }

    PSSpecifier *modelSpec = [self specifierForID:@"MODEL_STATUS"];
    if (modelSpec) {
        [modelSpec setProperty:modelText forKey:@"label"];
        [self reloadSpecifier:modelSpec animated:NO];
    }

    NSString *lastEngine = [SPConfig stringForKey:kSPKeyLastEngineUsed inPrefs:prefs];
    NSString *wpText = [SPConfig hasWallpaperAssets]
        ? (lastEngine.length ? [NSString stringWithFormat:@"Ready • %@", lastEngine] : @"Ready")
        : @"No wallpaper selected yet";
    PSSpecifier *wpSpec = [self specifierForID:@"WALLPAPER_STATUS"];
    if (wpSpec) {
        [wpSpec setProperty:wpText forKey:@"label"];
        [self reloadSpecifier:wpSpec animated:NO];
    }
}

#pragma mark - Actions

- (void)pickWallpaper:(PSSpecifier *)specifier {
    if (@available(iOS 14.0, *)) {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.selectionLimit = 1;
        cfg.filter = [PHPickerFilter imagesFilter];
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results API_AVAILABLE(ios(14.0)) {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *result = results.firstObject;
    if (!result) return;

    NSItemProvider *provider = result.itemProvider;
    [self showProgressAlertWithTitle:@"Creating 3D Scene..." message:@"Loading selected image..."];

    // Load raw data first so we can preserve embedded Portrait depth if available
    if ([provider hasItemConformingToTypeIdentifier:UTTypeImage.identifier]) {
        [provider loadDataRepresentationForTypeIdentifier:UTTypeImage.identifier
                                        completionHandler:^(NSData *data, NSError *error) {
            UIImage *img = data ? [UIImage imageWithData:data] : nil;
            if (img) {
                [self processPickedImage:img rawData:data];
            } else if ([provider canLoadObjectOfClass:[UIImage class]]) {
                [provider loadObjectOfClass:[UIImage class] completionHandler:^(id object, NSError *err2) {
                    if ([object isKindOfClass:[UIImage class]]) {
                        [self processPickedImage:(UIImage *)object rawData:nil];
                    } else {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [self hideProgressAlertThen:^{
                                [self showAlert:@"Error" message:@"Could not load the selected photo."];
                            }];
                        });
                    }
                }];
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self hideProgressAlertThen:^{
                        [self showAlert:@"Error" message:(error.localizedDescription ?: @"Could not read image data.")];
                    }];
                });
            }
        }];
    }
}

- (void)processPickedImage:(UIImage *)image rawData:(NSData *)rawData {
    [SPDepthGenerator generateAssetsFromImage:image
                                 originalData:rawData
                                     progress:^(float p, NSString *status) {
        self.progressBar.progress = p;
        self.progressAlert.message = [NSString stringWithFormat:@"%@\n", status];
    } completion:^(BOOL success, NSString *engineUsed, NSString *errorMessage) {
        [self hideProgressAlertThen:^{
            [self refreshStatusLabels];
            if (success) {
                SPPreviewViewController *preview = [[SPPreviewViewController alloc] init];
                preview.modalPresentationStyle = UIModalPresentationFullScreen;
                preview.engineSummary = engineUsed;
                __weak typeof(self) weakSelf = self;
                preview.onApplied = ^{
                    [weakSelf refreshStatusLabels];
                };
                [self presentViewController:preview animated:YES completion:nil];
            } else {
                [self showAlert:@"Generation Failed" message:(errorMessage ?: @"Unknown error.")];
            }
        }];
    }];
}

- (void)openLivePreview:(PSSpecifier *)specifier {
    if (![SPConfig hasWallpaperAssets]) {
        [self showAlert:@"No Wallpaper" message:@"Tap \"Pick Wallpaper & Generate 3D\" first to create a depth map."];
        return;
    }
    SPPreviewViewController *preview = [[SPPreviewViewController alloc] init];
    preview.modalPresentationStyle = UIModalPresentationFullScreen;
    NSDictionary *prefs = [SPConfig loadPreferences];
    preview.engineSummary = [SPConfig stringForKey:kSPKeyLastEngineUsed inPrefs:prefs];
    __weak typeof(self) weakSelf = self;
    preview.onApplied = ^{
        [weakSelf refreshStatusLabels];
    };
    [self presentViewController:preview animated:YES completion:nil];
}

- (void)rebuildDepthMap:(PSSpecifier *)specifier {
    UIImage *wp = [UIImage imageWithContentsOfFile:[SPConfig wallpaperPath]];
    if (!wp) {
        [self showAlert:@"No Wallpaper" message:@"Pick a wallpaper first."];
        return;
    }
    [self showProgressAlertWithTitle:@"Rebuilding 3D Depth..." message:@"Starting..."];
    [self processPickedImage:wp rawData:nil];
}

- (void)testCoreMLModel:(PSSpecifier *)specifier {
    [self showProgressAlertWithTitle:@"Testing CoreML Model..." message:@"Running Depth Anything V2 on device..."];
    self.progressBar.progress = 0.5f;
    [SPDepthGenerator verifyCoreMLModelWithCompletion:^(BOOL ok, NSString *message) {
        [self hideProgressAlertThen:^{
            [self refreshStatusLabels];
            [self showAlert:(ok ? @"CoreML Ready" : @"CoreML Unavailable") message:message];
        }];
    }];
}

- (void)clearWallpaper:(PSSpecifier *)specifier {
    [SPConfig clearWallpaperAssets];
    [self refreshStatusLabels];
    [self showAlert:@"Cleared" message:@"Cached SpatialWallpaper26 wallpaper and depth map removed."];
}

- (void)resetSettings:(PSSpecifier *)specifier {
    [SPConfig resetPreferences];
    [self reloadSpecifiers];
    [self refreshStatusLabels];
}

- (void)showProgressAlertWithTitle:(NSString *)title message:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.progressAlert) [self.progressAlert dismissViewControllerAnimated:NO completion:nil];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:[NSString stringWithFormat:@"%@\n", message]
                                                                preferredStyle:UIAlertControllerStyleAlert];
        UIProgressView *bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        bar.progress = 0.05f;
        [alert.view addSubview:bar];
        [NSLayoutConstraint activateConstraints:@[
            [bar.leadingAnchor constraintEqualToAnchor:alert.view.leadingAnchor constant:20],
            [bar.trailingAnchor constraintEqualToAnchor:alert.view.trailingAnchor constant:-20],
            [bar.bottomAnchor constraintEqualToAnchor:alert.view.bottomAnchor constant:-18]
        ]];
        self.progressAlert = alert;
        self.progressBar = bar;
        [self presentViewController:alert animated:YES completion:nil];
    });
}

- (void)hideProgressAlertThen:(dispatch_block_t)done {
    if (self.progressAlert) {
        UIAlertController *a = self.progressAlert;
        self.progressAlert = nil;
        self.progressBar = nil;
        [a dismissViewControllerAnimated:YES completion:done];
    } else if (done) {
        done();
    }
}

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title
                                                               message:message
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

@end
