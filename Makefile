# ServeMode menu-bar app. `make install` builds it, copies it to ~/Applications and starts it at login.
APP_NAME  := ServeMode
BUILD_APP := build/$(APP_NAME).app
BUILD_BIN := $(BUILD_APP)/Contents/MacOS/$(APP_NAME)
APP       := $(HOME)/Applications/$(APP_NAME).app
LABEL     := com.veedy.serve-mode-tray
AGENT     := $(HOME)/Library/LaunchAgents/$(LABEL).plist
DOMAIN    := gui/$(shell id -u)
SOURCES   := $(wildcard Sources/ServeMode/*.swift)

.PHONY: build install uninstall restart clean test
# A failed swiftc must not leave a target that looks up to date.
.DELETE_ON_ERROR:

build: $(BUILD_BIN)

$(BUILD_BIN): $(SOURCES) Resources/Info.plist Resources/AppIcon.icns Makefile
	rm -rf $(BUILD_APP)
	mkdir -p $(BUILD_APP)/Contents/MacOS $(BUILD_APP)/Contents/Resources
	cp Resources/Info.plist $(BUILD_APP)/Contents/Info.plist
	cp Resources/AppIcon.icns $(BUILD_APP)/Contents/Resources/AppIcon.icns
	swiftc -O -swift-version 5 -target arm64-apple-macos15 -o $@ $(SOURCES)
	codesign --force --sign - $(BUILD_APP)

install: build
	mkdir -p $(HOME)/.local/bin
	ln -sf "$(CURDIR)/bin/serve-mode" $(HOME)/.local/bin/serve-mode
	ln -sf "$(CURDIR)/bin/serve-mode-router" $(HOME)/.local/bin/serve-mode-router
	launchctl bootout $(DOMAIN)/$(LABEL) 2>/dev/null || true
	pkill -x $(APP_NAME) || true
	mkdir -p $(HOME)/Applications
	rm -rf $(APP)
	cp -R $(BUILD_APP) $(APP)
	sed 's|@APP@|$(APP)|' Resources/$(LABEL).plist > $(AGENT)
	launchctl bootstrap $(DOMAIN) $(AGENT)

restart:
	launchctl kickstart -k $(DOMAIN)/$(LABEL)

uninstall:
	launchctl bootout $(DOMAIN)/$(LABEL) 2>/dev/null || true
	rm -rf $(APP) $(AGENT)

test:
	zsh -n bin/serve-mode
	python3 -m py_compile bin/serve-mode-router
	tests/heavy-jobs.zsh

clean:
	rm -rf build
