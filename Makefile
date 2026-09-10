.PHONY: icons test test-ui

# xcodebuild's name-based destination matching is unreliable on this project, so the
# simulator's UDID is resolved at run time. Override either variable:
#   make test SIMULATOR_NAME="iPhone 17"
#   make test SIMULATOR_ID=<UDID>
SIMULATOR_NAME ?= iPhone 16
SIMULATOR_ID ?=

define resolve_udid
udid="$(SIMULATOR_ID)"; \
if [ -z "$$udid" ]; then \
	udid=$$(xcrun simctl list devices available \
		| grep -m1 "^ *$(SIMULATOR_NAME) (" \
		| grep -oE '[0-9A-F-]{36}'); \
fi; \
if [ -z "$$udid" ]; then \
	echo "No available simulator named '$(SIMULATOR_NAME)'."; \
	echo "Try: xcrun simctl list devices available"; \
	exit 1; \
fi
endef

## icons: Generate app icon PNGs from source SVGs in assets/.
## Requires: brew install librsvg
icons:
	scripts/generate-icons.sh

## test: Run the unit tests. Fast, no simulator UI.
test:
	@$(resolve_udid); \
	xcodebuild test -scheme ShieldBee -destination "id=$$udid" -only-testing:ShieldBeeTests

## test-ui: Run the UI tests. Slow — boots a simulator and drives the real app.
test-ui:
	@$(resolve_udid); \
	xcodebuild test -scheme ShieldBee -destination "id=$$udid" -only-testing:ShieldBeeUITests
