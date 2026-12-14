SHELL := /bin/bash
ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
VERSION := $(shell tr -d '[:space:]' < $(ROOT)/VERSION)

.PHONY: help check check-shell check-plymouth check-go check-rust lint-qml \
	build installer package install install-plymouth install-sddm clean

help:
	@printf '%s\n' \
	  'Hexin monorepo' \
	  '' \
	  '  make check              syntax, smoke, Go and Rust tests' \
	  '  make lint-qml           qmllint every shell QML file except shell.qml' \
	  '  make build              build the Rust CLI and both Go installers' \
	  '  make installer          build the web installer bundle in dist/' \
	  '  make package            build the hexin pacman package from this tree' \
	  '  make install            build and run the shell installer on this Arch system' \
	  '  make install-plymouth   install only the Plymouth boot splash' \
	  '  make install-sddm       install only the SDDM greeter theme' \
	  '  make clean              remove build output' \
	  '' \
	  "Version: $(VERSION)"

check: check-shell check-plymouth check-go check-rust
	@echo "All checks passed."

check-shell:
	@echo "== shell syntax and installer smoke test"
	@find "$(ROOT)/scripts" "$(ROOT)/plymouth" "$(ROOT)/installers" "$(ROOT)/dotfiles/bin" -type f \( -name '*.sh' -o -path '*/bin/*' \) -print0 | xargs -0 -r -n1 bash -n
	@"$(ROOT)/tests/install-smoke.sh"

check-plymouth:
	@echo "== Plymouth script syntax"
	@if command -v node >/dev/null 2>&1; then \
	  tmp="$$(mktemp --suffix=.js)"; \
	  sed -e 's/\bfun /function /g' -e 's/\bNULL\b/null/g' \
	    "$(ROOT)/plymouth/hexin/hexin.script" >"$$tmp"; \
	  node --check "$$tmp"; rc=$$?; rm -f "$$tmp"; exit $$rc; \
	else echo "node not found; skipping"; fi

check-go:
	@echo "== Go installers"
	@for d in installers/distro installers/shell; do \
	  echo "-- $$d"; (cd "$(ROOT)/$$d" && go test ./...); \
	done

check-rust:
	@echo "== Rust CLI"
	@cd "$(ROOT)/hexin-bin/cli" && cargo test --locked

lint-qml:
	@find "$(ROOT)/dotfiles/config/quickshell/hexin" -name '*.qml' ! -name 'shell.qml' -print0 |
	  xargs -0 -r -n1 qmllint

build:
	@cd "$(ROOT)/hexin-bin/cli" && cargo build --release --locked
	@cd "$(ROOT)/installers/distro" && go build -o hexin-installer .
	@cd "$(ROOT)/installers/shell" && go build -o hexin-shell-installer .

installer:
	@"$(ROOT)/scripts/build-installer.sh"

package:
	@"$(ROOT)/scripts/build-package.sh"

install: build
	@sudo "$(ROOT)/installers/shell/hexin-shell-installer"

install-plymouth:
	@"$(ROOT)/plymouth/hexin/install.sh"

install-sddm:
	@"$(ROOT)/scripts/install-sddm.sh"

clean:
	rm -rf "$(ROOT)/hexin-bin/cli/target" \
	  "$(ROOT)/hexin-bin/hexin-build/src" \
	  "$(ROOT)/hexin-bin/hexin-build/pkg" \
	  "$(ROOT)/hexin-bin/hexin-build/hexin-"*.tar.gz \
	  "$(ROOT)/hexin-bin/hexin-build/hexin-"*.pkg.tar.zst \
	  "$(ROOT)/installers/distro/hexin-installer" \
	  "$(ROOT)/installers/shell/hexin-shell-installer" \
	  "$(ROOT)/dist"
