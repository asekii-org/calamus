CRYSTAL ?= crystal
THREADS ?= 2
PREFIX ?= $(HOME)/.local

.PHONY: all help build install spec check docs

all: help

help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "%-8s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: ## Build bin/calamus
	mkdir -p bin
	$(CRYSTAL) build --release src/main.cr -o bin/calamus

install: build ## Install to PREFIX/bin
	install -Dm755 bin/calamus $(DESTDIR)$(PREFIX)/bin/calamus

spec: ## Run spec suite
	$(CRYSTAL) spec --threads $(THREADS)

check: ## Check the formatting
	$(CRYSTAL) tool format --check src spec

docs: ## Build the API reference
	$(CRYSTAL) docs src/calamus.cr
