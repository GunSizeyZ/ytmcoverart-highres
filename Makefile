export THEOS_PACKAGE_SCHEME ?= roothide
TARGET = iphone:clang:latest:15.0
ARCHS = arm64
INSTALL_TARGET_PROCESSES = YouTubeMusic

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = YTMHQArt
AMCoverArt_FILES = Tweak.x AMMatcher.m AMArtworkStore.m AMLog.m
AMCoverArt_CFLAGS = -fobjc-arc
AMCoverArt_FRAMEWORKS = UIKit Foundation ImageIO QuartzCore MediaPlayer

include $(THEOS_MAKE_PATH)/tweak.mk

