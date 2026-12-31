TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = roothide
INSTALL_TARGET_PROCESSES = YouTubeMusic

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = YTMHQArt
YTMHQArt_FILES = Tweak.x
YTMHQArt_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
YTMHQArt_FRAMEWORKS = UIKit MediaPlayer QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk
