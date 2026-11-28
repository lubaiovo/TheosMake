ARCHS = arm64
TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

TOOL_NAME = NativeTool
NativeTool_FILES = main.m
NativeTool_CFLAGS = -fobjc-arc
NativeTool_FRAMEWORKS = Foundation
NativeTool_INSTALL_PATH = /usr/bin

include $(THEOS_MAKE_PATH)/tool.mk
