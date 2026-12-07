APP_NAME        := Flickd
BIN_NAME        := flickd
BUNDLE_ID       := com.asisacy.flickd
APP_DIR         := /Applications/$(APP_NAME).app
LEGACY_APP_DIR  := $(HOME)/Applications/$(APP_NAME).app
LEGACY_PLIST    := $(HOME)/Library/LaunchAgents/$(BUNDLE_ID).plist
CONFIG_DST      := $(HOME)/.config/flickd/config.json
LOG_FILE        := $(HOME)/Library/Logs/flickd.log
BUILD_DIR       := build
MIN_MACOS       := 13.0
VERSION         ?= 0.1.0
ICON_ASSET      := assets/AppIcon.icns

SRC_FILES       := $(sort $(wildcard src/*.swift))
TEST_SRC_FILES  := src/Contracts.swift \
                   src/Config.swift \
                   src/Logger.swift \
                   src/Localization.swift \
                   src/GestureFilter.swift \
                   src/SystemIntegration.swift \
                   src/StatusBarController.swift \
                   $(sort $(wildcard tests/*.swift))

SWIFT_FLAGS     := -O -whole-module-optimization \
                   -import-objc-header src/MultitouchSupport.h \
                   -framework AppKit -framework CoreGraphics -framework ApplicationServices -framework IOKit -framework ServiceManagement

TEST_SWIFT_FLAGS := -Onone -g \
                    -framework AppKit -framework CoreGraphics -framework ApplicationServices -framework ServiceManagement

.PHONY: all build build-universal icon test package install uninstall restart reload status logs clean

all: build

build:
	@mkdir -p $(BUILD_DIR)
	swiftc $(SWIFT_FLAGS) $(SRC_FILES) -o $(BUILD_DIR)/$(BIN_NAME)
	@strip -x $(BUILD_DIR)/$(BIN_NAME)
	@ls -lh $(BUILD_DIR)/$(BIN_NAME)

build-universal:
	@mkdir -p $(BUILD_DIR)
	swiftc $(SWIFT_FLAGS) -target arm64-apple-macosx$(MIN_MACOS) $(SRC_FILES) -o $(BUILD_DIR)/$(BIN_NAME)-arm64
	swiftc $(SWIFT_FLAGS) -target x86_64-apple-macosx$(MIN_MACOS) $(SRC_FILES) -o $(BUILD_DIR)/$(BIN_NAME)-x86_64
	lipo -create -output $(BUILD_DIR)/$(BIN_NAME) $(BUILD_DIR)/$(BIN_NAME)-arm64 $(BUILD_DIR)/$(BIN_NAME)-x86_64
	@strip -x $(BUILD_DIR)/$(BIN_NAME)
	@rm -f $(BUILD_DIR)/$(BIN_NAME)-arm64 $(BUILD_DIR)/$(BIN_NAME)-x86_64
	@lipo -info $(BUILD_DIR)/$(BIN_NAME)
	@ls -lh $(BUILD_DIR)/$(BIN_NAME)

icon:
	swift scripts/generate-icon.swift $(ICON_ASSET)

$(ICON_ASSET): scripts/generate-icon.swift
	swift scripts/generate-icon.swift $(ICON_ASSET)

test:
	@mkdir -p $(BUILD_DIR)
	swiftc $(TEST_SWIFT_FLAGS) $(TEST_SRC_FILES) -o $(BUILD_DIR)/flickd-tests
	./$(BUILD_DIR)/flickd-tests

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

install: build $(ICON_ASSET)
	@echo "==> Cleaning up any legacy LaunchAgent or ~/Applications installation..."
	@-launchctl bootout gui/$$(id -u) "$(LEGACY_PLIST)" 2>/dev/null || true
	@rm -f "$(LEGACY_PLIST)"
	@rm -rf "$(LEGACY_APP_DIR)"
	@pkill -x $(BIN_NAME) 2>/dev/null || true
	@for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x $(BIN_NAME) >/dev/null || break; sleep 0.2; done
	@if pgrep -x $(BIN_NAME) >/dev/null; then pkill -KILL -x $(BIN_NAME) 2>/dev/null || true; sleep 0.2; fi
	@rm -rf "$(APP_DIR)"
	@mkdir -p "$(APP_DIR)/Contents/MacOS" "$(APP_DIR)/Contents/Resources" "$(HOME)/.config/flickd" "$(HOME)/Library/Logs"
	@cp "$(BUILD_DIR)/$(BIN_NAME)" "$(APP_DIR)/Contents/MacOS/$(BIN_NAME)"
	@chmod +x "$(APP_DIR)/Contents/MacOS/$(BIN_NAME)"
	@cp Info.plist "$(APP_DIR)/Contents/Info.plist"
	@plutil -replace CFBundleShortVersionString -string "$(VERSION)" "$(APP_DIR)/Contents/Info.plist"
	@cp "$(ICON_ASSET)" "$(APP_DIR)/Contents/Resources/AppIcon.icns"
	@cp -R Resources/*.lproj "$(APP_DIR)/Contents/Resources/"
	@xattr -dr com.apple.quarantine "$(APP_DIR)" 2>/dev/null || true
	@codesign --force --sign - --identifier $(BUNDLE_ID) "$(APP_DIR)"
	@codesign --verify --deep --strict "$(APP_DIR)"
	@if [ ! -f "$(CONFIG_DST)" ]; then cp config.example.json "$(CONFIG_DST)"; fi
	@open "$(APP_DIR)" || true
	@echo "Installed and launched $(APP_DIR) (config preserved at $(CONFIG_DST))"

uninstall:
	@pkill -x $(BIN_NAME) 2>/dev/null || true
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
