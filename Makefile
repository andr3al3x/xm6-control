.PHONY: help setup format lint test verify build bundle run install probe clean

APP_NAME := XM6Control
APP_BUNDLE := build/$(APP_NAME).app
INSTALL_DIR := /Applications
RESOLVED_INSTALL_DIR := $(patsubst ~%,$(HOME)%,$(INSTALL_DIR))

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

setup: ## Install repo tools via mise (SwiftLint, Periphery)
	mise install

format: ## Auto-format Swift sources and tests
	swift format format --in-place --configuration .swift-format -r -p Sources Tests

lint: ## Run SwiftLint and Apple swift-format lint
	./scripts/swiftlint.sh
	swift format lint --strict --configuration .swift-format -r -p Sources Tests

test: ## Run unit tests
	swift test

verify: ## Run full verification gate (SwiftLint, swift-format, tests + coverage, Periphery, release build)
	./scripts/verify.sh

build: ## Build release binary
	swift build -c release

bundle: ## Build and package standalone build/XM6Control.app
	./scripts/bundle.sh

run: bundle ## Build, package, and launch XM6Control.app
	./scripts/stop-app.sh
	open -n "$(APP_BUNDLE)"

install: bundle ## Package and install XM6Control.app into /Applications
	mkdir -p "$(RESOLVED_INSTALL_DIR)"
	rm -rf "$(RESOLVED_INSTALL_DIR)/$(APP_NAME).app"
	cp -R "$(APP_BUNDLE)" "$(RESOLVED_INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed to $(RESOLVED_INSTALL_DIR)/$(APP_NAME).app"

# `open` does not pass on the app's exit status; ProtocolProbe logs "Done. Disconnecting." only on success.
probe: bundle ## Run read-only MDR V2 protocol probe against paired WH-1000XM6
	rm -f /tmp/xm6-probe.txt
	open -W -n "$(APP_BUNDLE)" --args --probe --output /tmp/xm6-probe.txt
	cat /tmp/xm6-probe.txt
	@grep -qx "Done\. Disconnecting\." /tmp/xm6-probe.txt || { echo "ERROR: probe failed" >&2; exit 1; }

clean: ## Remove build artifacts (.build/ and build/)
	rm -rf .build build
