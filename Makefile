# ServeMode menu-bar app.
#   make install   build locally, bundle CLI + router, install ~/Applications/ServeMode.app and start at login
#   make release   build dist/ServeMode-v<VERSION>-arm64.tar.gz + dist/SHA256SUMS.txt for GitHub Releases
APP_NAME  := ServeMode
VERSION   := $(strip $(shell cat VERSION))
BUILD_APP := build/$(APP_NAME).app
BUILD_BIN := $(BUILD_APP)/Contents/MacOS/$(APP_NAME)
DIST_DIR  := dist
DIST_TGZ  := $(DIST_DIR)/$(APP_NAME)-v$(VERSION)-arm64.tar.gz
APP       := $(HOME)/Applications/$(APP_NAME).app
LABEL     := com.veedy.serve-mode-tray
AGENT     := $(HOME)/Library/LaunchAgents/$(LABEL).plist
DOMAIN    := gui/$(shell id -u)
SOURCES   := $(wildcard Sources/ServeMode/*.swift)

.PHONY: build install release uninstall restart clean test
# A failed swiftc must not leave a target that looks up to date.
.DELETE_ON_ERROR:

build: $(BUILD_BIN)

$(BUILD_BIN): $(SOURCES) Resources/Info.plist Resources/AppIcon.icns Resources/TensorFoldIcon.png Resources/SushiIcon.png Resources/$(LABEL).plist bin/serve-mode bin/serve-mode-router bin/serve_mode_core.py VERSION Makefile
	rm -rf $(BUILD_APP)
	mkdir -p $(BUILD_APP)/Contents/MacOS $(BUILD_APP)/Contents/Resources/bin
	sed 's|@VERSION@|$(VERSION)|g' Resources/Info.plist > $(BUILD_APP)/Contents/Info.plist
	cp Resources/AppIcon.icns $(BUILD_APP)/Contents/Resources/AppIcon.icns
	cp Resources/TensorFoldIcon.png $(BUILD_APP)/Contents/Resources/TensorFoldIcon.png
	cp Resources/SushiIcon.png $(BUILD_APP)/Contents/Resources/SushiIcon.png
	cp Resources/$(LABEL).plist $(BUILD_APP)/Contents/Resources/$(LABEL).plist
	cp VERSION $(BUILD_APP)/Contents/Resources/VERSION
	cp bin/serve-mode $(BUILD_APP)/Contents/Resources/bin/serve-mode
	cp bin/serve-mode-router $(BUILD_APP)/Contents/Resources/bin/serve-mode-router
	cp bin/serve_mode_core.py $(BUILD_APP)/Contents/Resources/bin/serve_mode_core.py
	chmod +x $(BUILD_APP)/Contents/Resources/bin/serve-mode $(BUILD_APP)/Contents/Resources/bin/serve-mode-router $(BUILD_APP)/Contents/Resources/bin/serve_mode_core.py
	swiftc -O -swift-version 5 -target arm64-apple-macos15 -o $@ $(SOURCES)
	codesign --force --sign - $(BUILD_APP)

install: build
	mkdir -p $(HOME)/.local/bin
	ln -sf "$(CURDIR)/bin/serve-mode" $(HOME)/.local/bin/serve-mode
	ln -sf "$(CURDIR)/bin/serve-mode-router" $(HOME)/.local/bin/serve-mode-router
	ln -sf "$(CURDIR)/bin/serve_mode_core.py" $(HOME)/.local/bin/serve_mode_core.py
	launchctl bootout $(DOMAIN)/$(LABEL) 2>/dev/null || true
	pkill -x $(APP_NAME) || true
	sleep 0.5
	mkdir -p $(HOME)/Applications $(HOME)/Library/LaunchAgents
	rm -rf $(APP)
	cp -R $(BUILD_APP) $(APP)
	sed 's|@APP@|$(APP)|' Resources/$(LABEL).plist > $(AGENT)
	@for i in 1 2 3 4 5; do \
		launchctl bootstrap $(DOMAIN) $(AGENT) 2>/dev/null && exit 0; \
		sleep 0.5; \
	done; \
	launchctl bootstrap $(DOMAIN) $(AGENT)

release: test build
	mkdir -p $(DIST_DIR)
	rm -f $(DIST_TGZ) $(DIST_DIR)/SHA256SUMS.txt
	tar -C build -czf $(DIST_TGZ) $(APP_NAME).app
	cd $(DIST_DIR) && shasum -a 256 $(APP_NAME)-v$(VERSION)-arm64.tar.gz > SHA256SUMS.txt
	@echo "Built $(DIST_TGZ):"
	@cat $(DIST_DIR)/SHA256SUMS.txt

restart:
	launchctl kickstart -k $(DOMAIN)/$(LABEL)

uninstall:
	launchctl bootout $(DOMAIN)/$(LABEL) 2>/dev/null || true
	rm -rf $(APP) $(AGENT)

TEST_SWIFT_SOURCES := $(filter-out Sources/ServeMode/main.swift,$(SOURCES))

test:
	zsh -n bin/serve-mode
	python3 -m py_compile bin/serve_mode_core.py bin/serve-mode-router
	bash -n install.sh
	tests/heavy-jobs.zsh
	tests/darkbloom-models.zsh
	tests/tensorfold-serve.zsh
	python3 tests/core-and-router.py
	mkdir -p build
	swiftc -swift-version 5 -target arm64-apple-macos15 -o build/ServeModeTests $(TEST_SWIFT_SOURCES) tests/swift-tests.swift
	./build/ServeModeTests

clean:
	rm -rf build $(DIST_DIR)
