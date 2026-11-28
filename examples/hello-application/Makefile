ARCHS = arm64
TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = NativeHelloApp
NativeHelloApp_FILES = main.m
NativeHelloApp_FRAMEWORKS = UIKit Foundation
NativeHelloApp_CFLAGS = -fobjc-arc
NativeHelloApp_RESOURCE_DIRS = Resources

include $(THEOS_MAKE_PATH)/application.mk
