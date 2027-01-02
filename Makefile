SHELL := /bin/bash

PACKAGE ?= agent-substrate-stack
XRD_DIR := apis/agentsubstratestacks
COMPOSITION := $(XRD_DIR)/composition.yaml
DEFINITION := $(XRD_DIR)/definition.yaml
CONFIGURATION := $(XRD_DIR)/configuration.yaml
RENDER_TESTS := $(wildcard tests/test-*)
E2E_TESTS := $(wildcard tests/e2etest-*)

clean:
	rm -rf _output
	rm -rf .up
	rm -f $(CONFIGURATION)

build:
	up project build

generate-configuration:
	@set -euo pipefail; \
	if command -v hops >/dev/null 2>&1; then \
		hops validate generate-configuration --path . --api-path "$(XRD_DIR)"; \
	else \
		python3 hack/generate-configuration.py "$(CONFIGURATION)"; \
	fi

EXAMPLES := \
    examples/agentsubstratestacks/minimal.yaml:: \
    examples/agentsubstratestacks/kagent.yaml:: \
    examples/agentsubstratestacks/external-database.yaml::

render\:all:
	@for entry in $(EXAMPLES); do \
		example=$${entry%%::*}; \
		echo "=== Rendering $$example ==="; \
		up composition render --xrd=$(DEFINITION) $(COMPOSITION) $$example --timeout=5m; \
	done

validate\:all: generate-configuration
	@for entry in $(EXAMPLES); do \
		example=$${entry%%::*}; \
		echo "=== Validating $$example ==="; \
		up composition render --xrd=$(DEFINITION) $(COMPOSITION) $$example \
			--include-full-xr --quiet --timeout=5m | \
			crossplane resource validate $(XRD_DIR) --error-on-missing-schemas -; \
	done

.PHONY: render validate generate-configuration test e2e
render: ; @$(MAKE) 'render:all'
validate: ; @$(MAKE) generate-configuration 'validate:all'

test:
	up test run $(RENDER_TESTS)

e2e:
	mkdir -p tests/e2etest-agent-substrate/env
	printf '%s\n' "$${GITHUB_RUN_ID:-local}" > tests/e2etest-agent-substrate/env/GITHUB_RUN_ID
	up test run $(E2E_TESTS) --e2e

publish:
	@if [ -z "$(tag)" ]; then echo "Error: tag is not set. Usage: make publish tag=<version>"; exit 1; fi
	up project build --push --tag $(tag)
