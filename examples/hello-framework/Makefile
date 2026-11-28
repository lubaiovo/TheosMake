ARCHS = arm64
TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

FRAMEWORK_NAME = NativeHelloFramework
NativeHelloFramework_FILES = NativeHelloFramework.m
NativeHelloFramework_FRAMEWORKS = Foundation
NativeHelloFramework_CFLAGS = -fobjc-arc
NativeHelloFramework_PUBLIC_HEADERS = Headers/NativeHelloFramework.h
NativeHelloFramework_RESOURCE_DIRS = Resources

include $(THEOS_MAKE_PATH)/framework.mk
