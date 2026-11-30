ARCHS = arm64e
TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = NativeArm64e
NativeArm64e_FILES = Pointers.c Dispatch.cpp Objective.mm
NativeArm64e_CFLAGS = -fobjc-arc
NativeArm64e_CCFLAGS = -std=c++17
NativeArm64e_FRAMEWORKS = Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
