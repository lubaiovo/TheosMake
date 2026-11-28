ARCHS = arm64
TARGET = iphone:clang:16.5:14.0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = NativeArchive
NativeArchive_FILES = Add.c Multiply.c
NativeArchive_LINKAGE_TYPE ?= both
NativeArchive_INSTALL_PATH = /usr/lib

include $(THEOS_MAKE_PATH)/library.mk
