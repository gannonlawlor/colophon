# Thin wrappers around scripts/. See README.md.
.PHONY: generate build test test-contract test-ui test-all

generate:
	scripts/generate.sh

build:
	scripts/build.sh

test:
	scripts/test.sh

test-contract:
	scripts/test-contract.sh

test-ui:
	scripts/test-ui.sh

test-all: test test-contract test-ui
