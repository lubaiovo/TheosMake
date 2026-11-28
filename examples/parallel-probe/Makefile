ARCHS = arm64
TARGET = iphone:clang:16.5:15.0
# Match Theos's parallel compilation phase; the top-level stage sequencing is
# intentionally serial in upstream Theos.
_THEOS_MAKE_PARALLEL = yes
include $(THEOS)/makefiles/common.mk

# Uses Theos defaults to verify that explicit -jN is not overwritten.
.PHONY: probe a b c d
probe: a b c d
a b c d:
	@echo start-$@; sleep 1; echo finish-$@

include $(THEOS_MAKE_PATH)/aggregate.mk
