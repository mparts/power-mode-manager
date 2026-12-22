# Power Mode Manager: developer targets.
# install and uninstall run install.sh and uninstall.sh, which ask before changing anything.

SHELL := /bin/bash

# Shell sources to lint.
LINT_DIRS  := bin lib
LINT_ROOT  := install.sh uninstall.sh
LINT_FILES  = $(shell find $(LINT_DIRS) -type f) $(LINT_ROOT) $(wildcard tests/*.bash tests/stubs/*)

.PHONY: lint test check-root-free install uninstall

lint: check-root-free
	@command -v shellcheck >/dev/null || { echo "shellcheck not found: install it (apt install shellcheck)"; exit 1; }
	@echo "shellcheck: $(words $(LINT_FILES)) file(s)"
	@shellcheck -x $(LINT_FILES) && echo "shellcheck: ok"

# Safety rule: pmm is user-level only, see docs/architecture.md.
check-root-free:
	@hits=$$(grep -rnE '\b(sudo|pkexec|doas)\b|\bsu ' $(LINT_DIRS) $(LINT_ROOT) 2>/dev/null); \
	if [ -n "$$hits" ]; then \
		echo "root-free check FAILED:"; echo "$$hits"; exit 1; \
	fi; \
	echo "root-free check: ok"

# bats -j needs GNU parallel. moreutils has another program with that name.
test: BATS_JOBS = $(shell parallel --version 2>/dev/null | grep -q '^GNU parallel' && echo -j 8)
test:
	@command -v bats >/dev/null || { echo "bats not found: install it (apt install bats)"; exit 1; }
	bats $(BATS_JOBS) tests/

install:
	bash install.sh

uninstall:
	bash uninstall.sh
