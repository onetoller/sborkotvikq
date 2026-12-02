ARCHS = arm64
TARGET = iphone:clang:latest:14.0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = ASCIIOverlay
ASCIIOverlay_FILES = Tweak.x
ASCIIOverlay_CFLAGS = -fobjc-arc
ASCIIOverlay_FRAMEWORKS = UIKit Foundation QuartzCore CoreGraphics AVFoundation CoreImage CoreVideo CoreMedia ReplayKit
ASCIIOverlay_LINKAGE_TYPE = dynamic

include $(THEOS_MAKE_PATH)/library.mk
