SHELL := /bin/bash
.DEFAULT_GOAL := help
.PHONY: help bootstrap deps doctor install fonts plugins parsers tools validate update upgrade capture bump hscroll check e2e test test-deps test-mini test-unit test-integration test-e2e scan commitlint changelog
help: ## Show available commands
	@awk 'BEGIN {FS = ":.*## "} /^[a-z0-9-]+:.*## / {printf "  %-12s %s\n", $$1, $$2}' Makefile

bootstrap: ## Fetch this setup (if needed), install deps and icon fonts, then install
	@bash scripts/bootstrap.sh

deps: ## Install macOS/Linux system dependencies (may need sudo)
	@bash scripts/deps.sh

doctor: ## Check system prerequisites and optional agent CLIs
	@bash scripts/doctor.sh

install: ## Back up local config, install pinned plugins, tools, parsers, icon fonts; validate
	@bash scripts/install.sh

fonts: ## Install Nerd Font files for Files/Git Devicons
	@bash scripts/fonts.sh

plugins: ## Install/restore plugin versions recorded in lazy-lock.json
	@bash scripts/plugins.sh restore

parsers: ## Install/update all configured Tree-sitter syntax parsers
	@bash -c 'source scripts/common.sh; run_lua "$$CONFIG_DIR/scripts/install-parsers.lua"'

tools: ## Install missing language servers, formatters and debuggers
	@bash -c 'source scripts/common.sh; run_lua "$$CONFIG_DIR/scripts/install-tools.lua"'

validate: ## Validate the installed config, plugins, parsers and tools
	@bash scripts/validate.sh

update: ## Pull this repo (fast-forward only), then install and validate
	@bash scripts/update.sh

upgrade: ## Upgrade plugins, refresh parsers, validate and save the new lockfile
	@bash scripts/plugins.sh upgrade
	@bash -c 'source scripts/common.sh; run_lua "$$CONFIG_DIR/scripts/install-parsers.lua"'
	@bash scripts/validate.sh
	@bash -c 'source scripts/common.sh; cp "$$CONFIG_DIR/lazy-lock.json" "$$SETUP_ROOT/nvim/lazy-lock.json"'

capture: ## Copy local configuration changes back into this repository
	@bash scripts/capture.sh

bump: ## Set the setup release version: make bump VERSION=1.2.3
	@bash scripts/bump.sh "$(VERSION)"

hscroll: ## Build the macOS terminal trackpad helper and load its LaunchAgent
	@bash scripts/hscroll.sh install

check: ## Check shell syntax and compile every Lua file without running it
	@bash scripts/check.sh

e2e: ## Exercise local chat focus and input using a simulated Neovim UI
	@bash scripts/e2e.sh

test: check e2e ## Syntax-check Lua/shell and run the simulated UI e2e tests

NVIM_TEST ?= NVIM_WRAPPER=0 nvim --clean --headless -n -u tests/minimal_init.lua

test-deps: ## Fetch mini.test into .deps/mini.test if missing
	@if [[ ! -d .deps/mini.test ]]; then mkdir -p .deps && git clone --depth 1 https://github.com/nvim-mini/mini.test .deps/mini.test; fi

test-mini: test-deps ## Run all mini.test unit, integration, and E2E suites
	@$(NVIM_TEST) -c "lua MiniTest.run()"

test-unit: test-deps ## Run mini.test unit suites
	@$(NVIM_TEST) -c "lua MiniTest.run({ collect = { find_files = function() return vim.fn.glob('tests/unit/test_*.lua', false, true) end } })"

test-integration: test-deps ## Run mini.test integration suites
	@$(NVIM_TEST) -c "lua MiniTest.run({ collect = { find_files = function() return vim.fn.glob('tests/integration/test_*.lua', false, true) end } })"

test-e2e: test-deps ## Run mini.test E2E suites
	@$(NVIM_TEST) -c "lua MiniTest.run({ collect = { find_files = function() return vim.fn.glob('tests/e2e/test_*.lua', false, true) end } })"

scan: ## Fail on OWASP SAST findings and moderate-or-higher npm advisories
	@bash scripts/scan.sh

commitlint: ## Check the latest commit message against Conventional Commits
	@pnpm exec commitlint --last --verbose

changelog: ## Validate every commit and regenerate CHANGELOG.md; NOTES=1.2.3 prints that section
	@if [[ -n "$(NOTES)" ]]; then bash scripts/changelog.sh --notes "$(NOTES)"; else bash scripts/changelog.sh; fi
