.PHONY: app run install test build clean signing-identity verify-privacy

APP := build/GustyShot.app

## Build the signed, sandboxed app bundle into build/GustyShot.app
app:
	./scripts/build-app.sh

## Build and launch
run: app
	open $(APP)

## Copy the app to ~/Applications
install: app
	mkdir -p "$(HOME)/Applications"
	rm -rf "$(HOME)/Applications/GustyShot.app"
	cp -R $(APP) "$(HOME)/Applications/GustyShot.app"
	@echo "Installed to ~/Applications/GustyShot.app"

## Debug build of all modules
build:
	swift build

## With only the Command Line Tools installed, SwiftPM doesn't reliably find Swift Testing's macro
## plugin ("plugin for module 'TestingMacros' not found"); point the compiler at it when it's there.
TESTING_PLUGINS := $(shell d="$$(xcode-select -p 2>/dev/null)/usr/lib/swift/host/plugins/testing"; [ -d "$$d" ] && echo "$$d")
TEST_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS))

## Run the test suite
test:
	swift test $(TEST_FLAGS)

## One-time: create a local signing identity so the Screen Recording grant survives rebuilds
signing-identity:
	./scripts/create-signing-identity.sh

## Show the entitlements macOS will enforce (proves there is no network access)
verify-privacy: app
	./scripts/verify-privacy.sh $(APP)

clean:
	rm -rf .build build
