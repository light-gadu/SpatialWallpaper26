#import "SPPreviewViewController.h"
#import "../Shared/SPConfig.h"
#import "../Shared/SPParallaxMetalView.h"
#import "../Shared/SPDepthGenerator.h"

@interface SPPreviewViewController ()
@property (nonatomic, strong) SPParallaxMetalView *bgView;
@property (nonatomic, strong) UILabel *clockLabel;
@property (nonatomic, strong) UILabel *dateLabel;
@property (nonatomic, strong) SPParallaxMetalView *fgView;
@property (nonatomic, strong) UIView *controlsPanel;
@property (nonatomic, strong) UISlider *strengthSlider;
@property (nonatomic, strong) UISlider *thresholdSlider;
@property (nonatomic, strong) UILabel *strengthValueLabel;
@property (nonatomic, strong) UILabel *thresholdValueLabel;
@property (nonatomic, strong) UIButton *depthToggleBtn;
@property (nonatomic, strong) UIButton *clockToggleBtn;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, assign) BOOL showClockDepth;
@property (nonatomic, assign) BOOL showDepthMap;
@property (nonatomic, strong) NSMutableDictionary *workingPrefs;
@end

@implementation SPPreviewViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    self.workingPrefs = [SPConfig loadPreferences];
    self.showClockDepth = [SPConfig boolForKey:kSPKeyClockDepthEnabled inPrefs:self.workingPrefs];

    CGRect bounds = self.view.bounds;

    // 1. Background 3D Parallax Metal layer
    self.bgView = [[SPParallaxMetalView alloc] initWithFrame:bounds foregroundOnly:NO];
    self.bgView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.bgView applyPreferences:self.workingPrefs];
    [self.bgView reloadAssetsFromDisk];
    [self.view addSubview:self.bgView];

    // 2. Mock Lock Screen date + translucent clock (sandwiched behind foreground cutout!)
    self.dateLabel = [[UILabel alloc] init];
    self.dateLabel.text = @"Monday, December 28";
    self.dateLabel.textAlignment = NSTextAlignmentCenter;
    self.dateLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    self.dateLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.86];
    self.dateLabel.layer.shadowColor = [UIColor blackColor].CGColor;
    self.dateLabel.layer.shadowOpacity = 0.25;
    self.dateLabel.layer.shadowRadius = 6;
    self.dateLabel.layer.shadowOffset = CGSizeZero;
    self.dateLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.dateLabel];

    self.clockLabel = [[UILabel alloc] init];
    self.clockLabel.text = @"10:31";
    self.clockLabel.textAlignment = NSTextAlignmentCenter;
    self.clockLabel.font = [UIFont systemFontOfSize:102 weight:UIFontWeightBold];
    self.clockLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.78];
    self.clockLabel.layer.shadowColor = [UIColor blackColor].CGColor;
    self.clockLabel.layer.shadowOpacity = 0.22;
    self.clockLabel.layer.shadowRadius = 10;
    self.clockLabel.layer.shadowOffset = CGSizeZero;
    self.clockLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.clockLabel];

    // 3. Foreground cutout layer above the clock
    self.fgView = [[SPParallaxMetalView alloc] initWithFrame:bounds foregroundOnly:YES];
    self.fgView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.fgView applyPreferences:self.workingPrefs];
    [self.fgView reloadAssetsFromDisk];
    self.fgView.hidden = !self.showClockDepth;
    [self.view addSubview:self.fgView];

    // Touch pan gesture to drag tilt smoothly in preview
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.view addGestureRecognizer:pan];

    // Top bar (Close + Engine badge)
    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.frame = CGRectMake(16, 52, 36, 36);
    closeBtn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    closeBtn.layer.cornerRadius = 18;
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    closeBtn.tintColor = [UIColor whiteColor];
    [closeBtn addTarget:self action:@selector(dismissPreview) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:closeBtn];

    self.hintLabel = [[UILabel alloc] init];
    self.hintLabel.text = self.engineSummary.length
        ? [NSString stringWithFormat:@"Tilt or drag • %@", self.engineSummary]
        : @"Tilt phone or drag to preview 3D";
    self.hintLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    self.hintLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.9];
    self.hintLabel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.42];
    self.hintLabel.textAlignment = NSTextAlignmentCenter;
    self.hintLabel.layer.cornerRadius = 13;
    self.hintLabel.clipsToBounds = YES;
    self.hintLabel.userInteractionEnabled = NO;
    [self.view addSubview:self.hintLabel];

    // Bottom floating glass control panel
    [self buildControlsPanel];
}

- (void)buildControlsPanel {
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    blur.layer.cornerRadius = 24;
    blur.clipsToBounds = YES;
    blur.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
    blur.layer.borderWidth = 0.75;
    self.controlsPanel = blur;
    [self.view addSubview:blur];

    UIView *content = blur.contentView;

    // Row 1: Quick toggle pills
    self.depthToggleBtn = [self makePillButton:@"Depth Map" icon:@"cube.transparent" action:@selector(toggleDepthMap)];
    self.clockToggleBtn = [self makePillButton:@"Clock Depth" icon:@"clock" action:@selector(toggleClockDepth)];
    UIButton *recenterBtn = [self makePillButton:@"Recenter" icon:@"scope" action:@selector(recenterGyro)];

    UIStackView *pillRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.depthToggleBtn, self.clockToggleBtn, recenterBtn]];
    pillRow.axis = UILayoutConstraintAxisHorizontal;
    pillRow.distribution = UIStackViewDistributionFillEqually;
    pillRow.spacing = 8;
    pillRow.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:pillRow];

    // Row 2: Strength slider
    UILabel *strTitle = [self makeSliderLabel:@"3D Strength"];
    self.strengthValueLabel = [self makeValueLabel];
    self.strengthSlider = [[UISlider alloc] init];
    self.strengthSlider.minimumValue = 0.2f;
    self.strengthSlider.maximumValue = 2.4f;
    self.strengthSlider.value = (float)[SPConfig doubleForKey:kSPKeyStrength inPrefs:self.workingPrefs];
    self.strengthSlider.minimumTrackTintColor = [UIColor systemCyanColor];
    [self.strengthSlider addTarget:self action:@selector(strengthChanged:) forControlEvents:UIControlEventValueChanged];
    self.strengthValueLabel.text = [NSString stringWithFormat:@"%.2f", self.strengthSlider.value];

    UIStackView *strHeader = [[UIStackView alloc] initWithArrangedSubviews:@[strTitle, self.strengthValueLabel]];
    strHeader.axis = UILayoutConstraintAxisHorizontal;

    // Row 3: Cutout threshold slider
    UILabel *thrTitle = [self makeSliderLabel:@"Clock Cutout Threshold"];
    self.thresholdValueLabel = [self makeValueLabel];
    self.thresholdSlider = [[UISlider alloc] init];
    self.thresholdSlider.minimumValue = 0.25f;
    self.thresholdSlider.maximumValue = 0.88f;
    self.thresholdSlider.value = (float)[SPConfig doubleForKey:kSPKeyDepthMaskThreshold inPrefs:self.workingPrefs];
    self.thresholdSlider.minimumTrackTintColor = [UIColor systemYellowColor];
    [self.thresholdSlider addTarget:self action:@selector(thresholdDragging:) forControlEvents:UIControlEventValueChanged];
    [self.thresholdSlider addTarget:self action:@selector(thresholdReleased:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    self.thresholdValueLabel.text = [NSString stringWithFormat:@"%.2f", self.thresholdSlider.value];

    UIStackView *thrHeader = [[UIStackView alloc] initWithArrangedSubviews:@[thrTitle, self.thresholdValueLabel]];
    thrHeader.axis = UILayoutConstraintAxisHorizontal;

    // Row 4: Apply button
    UIButton *applyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    applyBtn.backgroundColor = [UIColor systemBlueColor];
    [applyBtn setTitle:@"Apply to Lock Screen" forState:UIControlStateNormal];
    [applyBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    applyBtn.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    applyBtn.layer.cornerRadius = 14;
    [applyBtn addTarget:self action:@selector(applyAndClose) forControlEvents:UIControlEventTouchUpInside];
    [applyBtn.heightAnchor constraintEqualToConstant:46].active = YES;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[
        pillRow, strHeader, self.strengthSlider, thrHeader, self.thresholdSlider, applyBtn
    ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    [stack setCustomSpacing:12 afterView:pillRow];
    [stack setCustomSpacing:14 afterView:self.thresholdSlider];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [pillRow.heightAnchor constraintEqualToConstant:34],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16]
    ]];

    [self updatePillStyles];
}

- (UIButton *)makePillButton:(NSString *)title icon:(NSString *)icon action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    btn.layer.cornerRadius = 12;
    [btn setTitle:[NSString stringWithFormat:@" %@", title] forState:UIControlStateNormal];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
    [btn setImage:[UIImage systemImageNamed:icon withConfiguration:cfg] forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.tintColor = [UIColor whiteColor];
    btn.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.15];
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (UILabel *)makeSliderLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    l.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    return l;
}

- (UILabel *)makeValueLabel {
    UILabel *l = [[UILabel alloc] init];
    l.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    l.textColor = [UIColor whiteColor];
    l.textAlignment = NSTextAlignmentRight;
    return l;
}

- (void)updatePillStyles {
    self.depthToggleBtn.backgroundColor = self.showDepthMap
        ? [UIColor systemCyanColor]
        : [[UIColor whiteColor] colorWithAlphaComponent:0.15];
    self.clockToggleBtn.backgroundColor = self.showClockDepth
        ? [UIColor systemIndigoColor]
        : [[UIColor whiteColor] colorWithAlphaComponent:0.15];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize sz = self.view.bounds.size;
    UIEdgeInsets safe = self.view.safeAreaInsets;

    CGFloat topY = MAX(safe.top + 8, 48);
    self.hintLabel.frame = CGRectMake(62, topY + 5, sz.width - 78, 26);

    self.dateLabel.frame = CGRectMake(20, topY + 46, sz.width - 40, 26);
    self.clockLabel.frame = CGRectMake(20, topY + 66, sz.width - 40, 114);

    CGFloat panelW = MIN(sz.width - 28, 400);
    CGFloat panelH = 236;
    self.controlsPanel.frame = CGRectMake((sz.width - panelW) * 0.5,
                                          sz.height - panelH - MAX(safe.bottom, 14),
                                          panelW, panelH);
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.bgView startRendering];
    if (self.showClockDepth) [self.fgView startRendering];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.bgView stopRendering];
    [self.fgView stopRendering];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [pan translationInView:self.view];
        CGFloat nx = MAX(MIN(t.x / 120.0, 1.0), -1.0);
        CGFloat ny = MAX(MIN(t.y / 120.0, 1.0), -1.0);
        self.bgView.manualTiltActive = YES;
        self.fgView.manualTiltActive = YES;
        self.bgView.manualTilt = CGPointMake(nx, ny);
        self.fgView.manualTilt = CGPointMake(nx, ny);
    } else {
        self.bgView.manualTiltActive = NO;
        self.fgView.manualTiltActive = NO;
    }
}

- (void)toggleDepthMap {
    self.showDepthMap = !self.showDepthMap;
    self.bgView.showDepthPreview = self.showDepthMap;
    self.clockLabel.hidden = self.showDepthMap;
    self.dateLabel.hidden = self.showDepthMap;
    self.fgView.hidden = self.showDepthMap || !self.showClockDepth;
    if (self.fgView.hidden) [self.fgView stopRendering];
    else [self.fgView startRendering];
    [self updatePillStyles];
}

- (void)toggleClockDepth {
    self.showClockDepth = !self.showClockDepth;
    self.workingPrefs[kSPKeyClockDepthEnabled] = @(self.showClockDepth);
    self.fgView.hidden = !self.showClockDepth || self.showDepthMap;
    if (self.fgView.hidden) [self.fgView stopRendering];
    else [self.fgView startRendering];
    [self updatePillStyles];
}

- (void)recenterGyro {
    [self.bgView recenter];
}

- (void)strengthChanged:(UISlider *)slider {
    self.bgView.strength = slider.value;
    self.fgView.strength = slider.value;
    self.strengthValueLabel.text = [NSString stringWithFormat:@"%.2f", slider.value];
    self.workingPrefs[kSPKeyStrength] = @(slider.value);
}

- (void)thresholdDragging:(UISlider *)slider {
    self.fgView.maskThreshold = slider.value;
    self.thresholdValueLabel.text = [NSString stringWithFormat:@"%.2f", slider.value];
    self.workingPrefs[kSPKeyDepthMaskThreshold] = @(slider.value);
    if (!self.showClockDepth && !self.showDepthMap) {
        self.showClockDepth = YES;
        self.workingPrefs[kSPKeyClockDepthEnabled] = @YES;
        self.fgView.hidden = NO;
        [self.fgView startRendering];
        [self updatePillStyles];
    }
}

- (void)thresholdReleased:(UISlider *)slider {
    self.fgView.maskThreshold = slider.value;
    self.workingPrefs[kSPKeyDepthMaskThreshold] = @(slider.value);
}

- (void)applyAndClose {
    self.workingPrefs[kSPKeyEnabled] = @YES;
    [SPConfig savePreferences:self.workingPrefs];
    [SPConfig postNotification:kSPPrefsChangedNotification];
    [SPConfig postNotification:kSPWallpaperChangedNotification];
    if (self.onApplied) self.onApplied();
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)dismissPreview {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

@end
