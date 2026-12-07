APP_NAME        := Flickd
BIN_NAME        := flickd
BUNDLE_ID       := com.asisacy.flickd
APP_DIR         := /Applications/$(APP_NAME).app
LEGACY_APP_DIR  := $(HOME)/Applications/$(APP_NAME).app
LEGACY_PLIST    := $(HOME)/Library/LaunchAgents/$(BUNDLE_ID).plist
CONFIG_DST      := $(HOME)/.config/flickd/config.json
LOG_FILE        := $(HOME)/Library/Logs/flickd.log
BUILD_DIR       := build
HOST_ARCH       := $(shell uname -m)
MIN_MACOS       := 13.0
VERSION         ?= 0.2.1
ICON_ASSET      := assets/AppIcon.icns
BUNDLE_TEST_APP := $(BUILD_DIR)/FlickdBundleTests.app
BUNDLE_TEST_ID  := $(BUNDLE_ID).bundle-selftest

SRC_FILES       := $(sort $(wildcard src/*.swift))
TEST_SRC_FILES  := $(filter-out src/main.swift,$(SRC_FILES)) \
                   $(sort $(wildcard tests/*.swift))

SWIFT_FLAGS     := -O -whole-module-optimization \
                   -import-objc-header src/MultitouchSupport.h \
                   -framework AppKit -framework CoreGraphics -framework ApplicationServices -framework IOKit -framework ServiceManagement

TEST_SWIFT_FLAGS := -Onone -g \
                    -import-objc-header src/MultitouchSupport.h \
                    -framework AppKit -framework CoreGraphics -framework ApplicationServices -framework IOKit -framework ServiceManagement

.PHONY: all build build-universal bundle icon test package install uninstall restart reload status logs clean

all: build

build:
	@mkdir -p $(BUILD_DIR)
	swiftc $(SWIFT_FLAGS) -target $(HOST_ARCH)-apple-macosx$(MIN_MACOS) $(SRC_FILES) -o $(BUILD_DIR)/$(BIN_NAME)
	@codesign --remove-signature $(BUILD_DIR)/$(BIN_NAME) 2>/dev/null || true
	@strip -x $(BUILD_DIR)/$(BIN_NAME)
	@codesign --force --sign - --identifier $(BUNDLE_ID) $(BUILD_DIR)/$(BIN_NAME)
	@codesign --verify --strict $(BUILD_DIR)/$(BIN_NAME)
	@ls -lh $(BUILD_DIR)/$(BIN_NAME)

build-universal:
	@mkdir -p $(BUILD_DIR)
	swiftc $(SWIFT_FLAGS) -target arm64-apple-macosx$(MIN_MACOS) $(SRC_FILES) -o $(BUILD_DIR)/$(BIN_NAME)-arm64
	swiftc $(SWIFT_FLAGS) -target x86_64-apple-macosx$(MIN_MACOS) $(SRC_FILES) -o $(BUILD_DIR)/$(BIN_NAME)-x86_64
	lipo -create -output $(BUILD_DIR)/$(BIN_NAME) $(BUILD_DIR)/$(BIN_NAME)-arm64 $(BUILD_DIR)/$(BIN_NAME)-x86_64
	@codesign --remove-signature $(BUILD_DIR)/$(BIN_NAME) 2>/dev/null || true
	@strip -x $(BUILD_DIR)/$(BIN_NAME)
	@codesign --force --sign - --identifier $(BUNDLE_ID) $(BUILD_DIR)/$(BIN_NAME)
	@codesign --verify --strict $(BUILD_DIR)/$(BIN_NAME)
	@rm -f $(BUILD_DIR)/$(BIN_NAME)-arm64 $(BUILD_DIR)/$(BIN_NAME)-x86_64
	@lipo -info $(BUILD_DIR)/$(BIN_NAME)
	@ls -lh $(BUILD_DIR)/$(BIN_NAME)

icon:
	swift scripts/generate-icon.swift $(ICON_ASSET)

$(ICON_ASSET): scripts/generate-icon.swift
	swift scripts/generate-icon.swift $(ICON_ASSET)

bundle: build $(ICON_ASSET)
	@rm -rf "$(BUILD_DIR)/$(APP_NAME).app"
	@mkdir -p "$(BUILD_DIR)/$(APP_NAME).app/Contents/MacOS" "$(BUILD_DIR)/$(APP_NAME).app/Contents/Resources"
	@cp "$(BUILD_DIR)/$(BIN_NAME)" "$(BUILD_DIR)/$(APP_NAME).app/Contents/MacOS/$(BIN_NAME)"
	@chmod +x "$(BUILD_DIR)/$(APP_NAME).app/Contents/MacOS/$(BIN_NAME)"
	@cp Info.plist "$(BUILD_DIR)/$(APP_NAME).app/Contents/Info.plist"
	@plutil -replace CFBundleShortVersionString -string "$(VERSION)" "$(BUILD_DIR)/$(APP_NAME).app/Contents/Info.plist"
	@cp "$(ICON_ASSET)" "$(BUILD_DIR)/$(APP_NAME).app/Contents/Resources/AppIcon.icns"
	@cp -R Resources/*.lproj "$(BUILD_DIR)/$(APP_NAME).app/Contents/Resources/"
	@codesign --force --sign - --identifier $(BUNDLE_ID) "$(BUILD_DIR)/$(APP_NAME).app"
	@codesign --verify --deep --strict "$(BUILD_DIR)/$(APP_NAME).app"

test: bundle
	@mkdir -p $(BUILD_DIR)
	swiftc $(TEST_SWIFT_FLAGS) -target $(HOST_ARCH)-apple-macosx$(MIN_MACOS) $(TEST_SRC_FILES) -o $(BUILD_DIR)/flickd-tests
	@rm -rf "$(BUNDLE_TEST_APP)"
	@mkdir -p "$(BUNDLE_TEST_APP)/Contents/MacOS" "$(BUNDLE_TEST_APP)/Contents/Resources"
	@cp "$(BUILD_DIR)/flickd-tests" "$(BUNDLE_TEST_APP)/Contents/MacOS/flickd-bundle-tests"
	@chmod +x "$(BUNDLE_TEST_APP)/Contents/MacOS/flickd-bundle-tests"
	@cp Info.plist "$(BUNDLE_TEST_APP)/Contents/Info.plist"
	@plutil -replace CFBundleExecutable -string "flickd-bundle-tests" "$(BUNDLE_TEST_APP)/Contents/Info.plist"
	@plutil -replace CFBundleIdentifier -string "$(BUNDLE_TEST_ID)" "$(BUNDLE_TEST_APP)/Contents/Info.plist"
	@plutil -replace CFBundleName -string "FlickdBundleTests" "$(BUNDLE_TEST_APP)/Contents/Info.plist"
	@plutil -replace CFBundleDisplayName -string "FlickdBundleTests" "$(BUNDLE_TEST_APP)/Contents/Info.plist"
	@cp "$(ICON_ASSET)" "$(BUNDLE_TEST_APP)/Contents/Resources/AppIcon.icns"
	@cp -R Resources/*.lproj "$(BUNDLE_TEST_APP)/Contents/Resources/"
	@codesign --force --sign - --identifier "$(BUNDLE_TEST_ID)" "$(BUNDLE_TEST_APP)"
	@codesign --verify --deep --strict "$(BUNDLE_TEST_APP)"
	@echo "==> Running unit, engine & multi-process E2E tests..."
	FLICKD_TEST_APP_PATH="$(CURDIR)/$(BUILD_DIR)/$(APP_NAME).app" ./$(BUILD_DIR)/flickd-tests
	@echo ""
	@echo "==> Running real signed .app bundle forward-flow tests..."
	./"$(BUNDLE_TEST_APP)/Contents/MacOS/flickd-bundle-tests"

STAGE_DIR       := $(BUILD_DIR)/$(APP_NAME)-v$(VERSION)

package: build-universal $(ICON_ASSET)
	@rm -rf "$(STAGE_DIR)"
	@mkdir -p "$(STAGE_DIR)/$(APP_NAME).app/Contents/MacOS" "$(STAGE_DIR)/$(APP_NAME).app/Contents/Resources"
	@cp "$(BUILD_DIR)/$(BIN_NAME)" "$(STAGE_DIR)/$(APP_NAME).app/Contents/MacOS/$(BIN_NAME)"
	@chmod +x "$(STAGE_DIR)/$(APP_NAME).app/Contents/MacOS/$(BIN_NAME)"
	@cp Info.plist "$(STAGE_DIR)/$(APP_NAME).app/Contents/Info.plist"
	@plutil -replace CFBundleShortVersionString -string "$(VERSION)" "$(STAGE_DIR)/$(APP_NAME).app/Contents/Info.plist"
	@cp "$(ICON_ASSET)" "$(STAGE_DIR)/$(APP_NAME).app/Contents/Resources/AppIcon.icns"
	@cp -R Resources/*.lproj "$(STAGE_DIR)/$(APP_NAME).app/Contents/Resources/"
	@codesign --force --sign - --identifier $(BUNDLE_ID) "$(STAGE_DIR)/$(APP_NAME).app"
	@codesign --verify --deep --strict "$(STAGE_DIR)/$(APP_NAME).app"
	@cp install.sh config.example.json README.md README.zh-CN.md LICENSE "$(STAGE_DIR)/"
	@chmod +x "$(STAGE_DIR)/install.sh"
	@ditto -c -k --norsrc --keepParent "$(STAGE_DIR)" "$(BUILD_DIR)/$(APP_NAME)-v$(VERSION)-macos-universal.zip"
	@(cd "$(BUILD_DIR)" && shasum -a 256 "$(APP_NAME)-v$(VERSION)-macos-universal.zip" > SHA256SUMS.txt)
	@ls -lh "$(BUILD_DIR)/$(APP_NAME)-v$(VERSION)-macos-universal.zip" "$(BUILD_DIR)/SHA256SUMS.txt"

install: bundle
	@echo "==> Cleaning up any legacy LaunchAgent or ~/Applications installation..."
	@-launchctl bootout gui/$$(id -u) "$(LEGACY_PLIST)" 2>/dev/null || true
	@rm -f "$(LEGACY_PLIST)"
	@rm -rf "$(LEGACY_APP_DIR)"
	@pkill -x $(BIN_NAME) 2>/dev/null || true
	@for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x $(BIN_NAME) >/dev/null || break; sleep 0.2; done
	@if pgrep -x $(BIN_NAME) >/dev/null; then pkill -KILL -x $(BIN_NAME) 2>/dev/null || true; sleep 0.2; fi
	@rm -rf "$(APP_DIR)"
	@mkdir -p "$(HOME)/.config/flickd" "$(HOME)/Library/Logs"
	@ditto "$(BUILD_DIR)/$(APP_NAME).app" "$(APP_DIR)"
	@xattr -dr com.apple.quarantine "$(APP_DIR)" 2>/dev/null || true
	@codesign --verify --deep --strict "$(APP_DIR)"
	@if [ ! -f "$(CONFIG_DST)" ]; then cp config.example.json "$(CONFIG_DST)"; fi
	@open "$(APP_DIR)" || true
	@echo "Installed and launched $(APP_DIR) (config preserved at $(CONFIG_DST))"

uninstall:
	@if [ -x "$(APP_DIR)/Contents/MacOS/$(BIN_NAME)" ] && "$(APP_DIR)/Contents/MacOS/$(BIN_NAME)" --help 2>/dev/null | grep -q -- '--unregister-login-item'; then "$(APP_DIR)/Contents/MacOS/$(BIN_NAME)" --unregister-login-item 2>/dev/null || true; fi
	@pkill -x $(BIN_NAME) 2>/dev/null || true
	@for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x $(BIN_NAME) >/dev/null || break; sleep 0.2; done
	@if pgrep -x $(BIN_NAME) >/dev/null; then pkill -KILL -x $(BIN_NAME) 2>/dev/null || true; sleep 0.2; fi
	@-launchctl bootout gui/$$(id -u) "$(LEGACY_PLIST)" 2>/dev/null || true
	@rm -f "$(LEGACY_PLIST)"
	@rm -rf "$(LEGACY_APP_DIR)" "$(APP_DIR)"
	@echo "Uninstalled $(APP_NAME). Config kept at $(CONFIG_DST)."

restart:
	@pkill -x $(BIN_NAME) 2>/dev/null || true
	@for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x $(BIN_NAME) >/dev/null || break; sleep 0.2; done
	@open "$(APP_DIR)"

reload:
	@pkill -HUP -x $(BIN_NAME) && echo "Sent SIGHUP to $(BIN_NAME)"

status:
	@if pgrep -x $(BIN_NAME) >/dev/null; then \
		pgrep -ax $(BIN_NAME); \
		ps -o pid,rss,vsz,%cpu,etime,comm -p $$(pgrep -x $(BIN_NAME) | tr '\n' ',' | sed 's/,$$//'); \
	else \
		echo "Not running"; \
	fi

logs:
	@tail -n 30 "$(LOG_FILE)" 2>/dev/null || echo "No logs yet"

clean:
	@rm -rf $(BUILD_DIR)
