# Makefile - macOS 侧编译入口。与 build_ios.py 等价，只是更贴近手敲习惯。
# 用法： make            # 编 dylib + 启动器 app + 签名
#        make ipa        # 再打一个启动器 ipa
#        make inject GAME_APP=/path/ShadowTrackerExtra.app FINAL_IPA=build/和平精英-光头强AI.ipa
#        make clean

PYTHON ?= python3
SDK    ?= $(shell xcrun --sdk iphoneos --show-sdk-path)
# A12 及以上（iPhone XS 之后）跑 arm64e，老机器跑 arm64；两个切片一起编，一条包通吃。
ARCHS  ?= arm64 arm64e
ARCH   ?= $(ARCHS)
MINIOS ?= 15.0
BUILD  := build
TWEAK  := $(BUILD)/PeaceEliteTweak.dylib
APP    := $(BUILD)/PeaceElite.app
LDID   ?= ldid

TWEAK_SRC := $(wildcard tweak/*.mm) $(wildcard tweak/*.m)
APP_SRC   := $(wildcard app/*.m)

COMMON := -arch $(ARCH) -miphoneos-version-min=$(MINIOS) -isysroot $(SDK) -Itweak
OBJCXX := -std=gnu++20 -fobjc-arc -O2 -fvisibility=hidden -Wno-deprecated-declarations
OBJC   := -fobjc-arc -O2

FRAMEWORKS := -framework Foundation -framework UIKit -framework CoreGraphics \
              -framework CoreMotion -framework QuartzCore -framework IOKit -framework Security

.PHONY: all tweak app sign ipa inject check clean
all: sign

$(BUILD):
	mkdir -p $(BUILD)

tweak: $(TWEAK)

$(TWEAK): $(TWEAK_SRC) | $(BUILD)
	xcrun clang++ -dynamiclib $(COMMON) $(OBJCXX) \
	  -install_name @executable_path/Frameworks/PeaceEliteTweak.dylib \
	  -current_version 1.0.0 -compatibility_version 1.0.0 \
	  $(TWEAK_SRC) $(FRAMEWORKS) -o $@

app: $(APP)/PeaceElite

$(APP)/PeaceElite: $(APP_SRC) app/Info.plist | $(BUILD)
	mkdir -p $(APP)
	xcrun clang $(COMMON) $(OBJC) $(APP_SRC) \
	  -framework Foundation -framework UIKit -o $(APP)/PeaceElite
	cp app/Info.plist $(APP)/Info.plist
	mkdir -p $(APP)/Frameworks

sign: tweak app
	mkdir -p $(APP)/Frameworks
	cp $(TWEAK) $(APP)/Frameworks/
	$(LDID) -Sentitlements/tweak.entitlements $(APP)/Frameworks/PeaceEliteTweak.dylib
	$(LDID) -Sentitlements/app.entitlements $(APP)/PeaceElite
	@echo "已签名：$(APP)"

ipa: sign
	$(PYTHON) tools/make_ipa.py --app $(APP) --output $(BUILD)/PeaceEliteLauncher.ipa

inject: sign
	@test -n "$(GAME_APP)" || (echo "需要 GAME_APP=解包后的游戏 .app 路径"; exit 1)
	$(PYTHON) tools/build_ios.py --game-app "$(GAME_APP)" \
	  $(if $(FINAL_IPA),--output "$(FINAL_IPA)",)

check:
	$(PYTHON) -m py_compile tools/insert_dylib.py tools/make_ipa.py tools/build_ios.py
	@echo "脚本语法检查通过"

clean:
	rm -rf $(BUILD)
