export THEOS_PACKAGE_SCHEME = rootless
export ARCHS = arm64 arm64e
export TARGET = iphone:clang:latest:15.0
export DEBUG = 0
export FINAL_PACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Spatial26

Spatial26_FILES = \
	Tweak/Tweak.xm \
	Shared/SPConfig.m \
	Shared/SPParallaxMetalView.m
Spatial26_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR)/Tweak -I$(THEOS_PROJECT_DIR)/Shared
Spatial26_FRAMEWORKS = Foundation UIKit QuartzCore CoreGraphics Metal CoreMotion

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Prefs Tool
include $(THEOS_MAKE_PATH)/aggregate.mk

INSTALL_TARGET_PROCESSES = SpringBoard
