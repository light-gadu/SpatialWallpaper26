include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = Spatial26Prefs

Spatial26Prefs_FILES = \
	SPPrefsRootListController.m \
	SPPreviewViewController.m \
	SPModelDownloader.m \
	../Shared/SPConfig.m \
	../Shared/SPDepthGenerator.m \
	../Shared/SPParallaxMetalView.m
Spatial26Prefs_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore Metal CoreMotion Vision ImageIO AVFoundation CoreVideo CoreImage PhotosUI
Spatial26Prefs_LDFLAGS = -undefined dynamic_lookup -lz
Spatial26Prefs_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR)/Prefs -I$(THEOS_PROJECT_DIR)/Shared
Spatial26Prefs_INSTALL_PATH = /Library/PreferenceBundles
Spatial26Prefs_RESOURCE_DIRS = Resources

include $(THEOS_MAKE_PATH)/bundle.mk
