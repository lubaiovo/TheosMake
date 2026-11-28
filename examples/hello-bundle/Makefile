ARCHS = arm64
TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = NativeHelloBundle
NativeHelloBundle_FILES = NativeHelloBundle.m
NativeHelloBundle_FRAMEWORKS = Foundation
NativeHelloBundle_CFLAGS = -fobjc-arc
NativeHelloBundle_INSTALL_PATH = /Library/Application Support/TheosMake
NativeHelloBundle_RESOURCE_DIRS = Resources

include $(THEOS_MAKE_PATH)/bundle.mk
