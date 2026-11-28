ARCHS = arm64
TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = NativeMath
NativeMath_FILES = NativeMath.cpp
NativeMath_CXXFLAGS = -std=c++17
NativeMath_INSTALL_PATH = /usr/lib

include $(THEOS_MAKE_PATH)/library.mk
