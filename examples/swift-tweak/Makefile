TARGET := iphone:clang:16.5:14.0
ARCHS = arm64 arm64e
THEOSMAKE_COMPILER = standard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SwiftTweak
SwiftTweak_FILES = Tweak.x Greeter.swift
SwiftTweak_FRAMEWORKS = Foundation
SwiftTweak_CFLAGS = -fobjc-arc

include $(THEOS)/makefiles/tweak.mk
