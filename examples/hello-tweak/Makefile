ARCHS = arm64
TARGET = iphone:clang:16.5:15.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = NativeHello
NativeHello_FILES = Tweak.x Helpers.c
NativeHello_CFLAGS = -fobjc-arc
NativeHello_FRAMEWORKS = Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
