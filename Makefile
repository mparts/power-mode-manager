# Power Mode Manager: developer targets.
# install/uninstall arrive with the installer step.

SHELL := /bin/bash

# Shell sources to lint. The v1 scripts at the repo root are not linted (being removed).
LINT_DIRS  := bin lib
LINT_ROOT  := install.sh
LINT_FILES  = $(shell find $(LINT_DIRS) -type f 2>/dev/null) $(LINT_ROOT) $(wildcard tests/*.bash)

.PHONY: lint test check-root-free

lint: check-root-free
	@command -v shellcheck >/dev/null || { echo "shellcheck not found: install it (apt install shellcheck)"; exit 1; }
	@if [ -n "$(strip $(LINT_FILES))" ]; then \
		echo "shellcheck: $(words $(LINT_FILES)) file(s)"; \
		shellcheck -x $(LINT_FILES) && echo "shellcheck: ok"; \
	else \
		echo "shellcheck: no files yet"; \
	fi

# Safety rule: pmm is user-level only (design §9.1).
check-root-free:
	@hits=$$(grep -rnE '\b(sudo|pkexec|doas)\b|\bsu ' $(LINT_DIRS) $(LINT_ROOT) 2>/dev/null); \
	if [ -n "$$hits" ]; then \
		echo "root-free check FAILED:"; echo "$$hits"; exit 1; \
	fi; \
	echo "root-free check: ok"

test:
	@command -v bats >/dev/null || { echo "bats not found: install it (apt install bats)"; exit 1; }
	bats tests/
