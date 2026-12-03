# ServeMode menu-bar app. `make install` builds it, copies it to ~/Applications and starts it at login.
APP_NAME  := ServeMode
BUILD_APP := build/$(APP_NAME).app
APP       := $(HOME)/Applications/$(APP_NAME).app
LABEL     := com.veedy.serve-mode-tray
AGENT     := $(HOME)/Library/LaunchAgents/$(LABEL).plist
DOMAIN    := gui/$(shell id -u)
SOURCES   := $(wildcard Sources/ServeMode/*.swift)

.PHONY: build install uninstall restart clean test

build: $(BUILD_APP)

$(BUILD_APP): $(SOURCES) Resources/Info.plist
	rm -rf $@
	mkdir -p $@/Contents/MacOS
	cp Resources/Info.plist $@/Contents/Info.plist
	swiftc -O -swift-version 5 -target arm64-apple-macos14 -o $@/Contents/MacOS/$(APP_NAME) $(SOURCES)
	codesign --force --sign - $@

install: build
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
	tests/heavy-jobs.zsh

clean:
	rm -rf build
