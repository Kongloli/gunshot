TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = GooglePhotos MobileSlideShow
include $(THEOS)/makefiles/common.mk
include sources.mk
TWEAK_NAME = Gunshot
Gunshot_FILES = Tweak.xm Shared/IPCClient.m Shared/GSSandboxAccess.m Shared/GSDiscovery.c $(GUNSHOT_HOST_FILES)
GS_PKG_VER := $(shell awk '/^Version:/{print $$2}' control)
GS_GIT_SHA := $(shell git rev-parse --short=7 HEAD 2>/dev/null || echo local)
GS_BLD_DATE := $(shell TZ=Asia/Shanghai date +%Y-%m-%d 2>/dev/null || date -u +%Y-%m-%d)
Gunshot_CFLAGS = -fobjc-arc -fblocks -IShared -DGS_PACKAGE_VERSION=\"$(GS_PKG_VER)\" -DGS_BUILD_COMMIT=\"$(GS_GIT_SHA)\" -DGS_BUILD_DATE=\"$(GS_BLD_DATE)\"
Gunshot_FRAMEWORKS = UIKit Foundation CoreGraphics Photos PhotosUI UniformTypeIdentifiers
include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += Daemon
include $(THEOS_MAKE_PATH)/aggregate.mk
before-all::
	@test -f .build/libgotohp.a || (echo 'Run scripts/build-go.sh first'; exit 1)
after-stage::
	python3 scripts/stage.py "$(THEOS_STAGING_DIR)" "$(THEOS_PACKAGE_INSTALL_PREFIX)"
