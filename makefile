CRYSTAL ?= crystal
SHARDS ?= shards
THREADS ?= 2
PREFIX ?= $(HOME)/.local
DESTDIR ?=
NAME = calamus
BINDIR = $(DESTDIR)$(PREFIX)/bin

# The themes and the emoji table in share/ are embedded in the program.
# lib/ counts too, since shard.override.yml links it to local checkouts.
SOURCES = shard.yml $(shell find src -name '*.cr') $(shell find share -type f) \
	$(foreach dir,$(wildcard lib/*/src),$(shell find -L $(dir) -type f))

.PHONY: all help build install uninstall spec check docs clean

all: help

help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "%-10s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: bin/$(NAME) ## Build bin/calamus

bin/$(NAME): $(SOURCES)
	$(SHARDS) build --release --no-debug $(NAME)
	@touch $@

install: build ## Install to PREFIX/bin
	install -Dm755 bin/$(NAME) $(BINDIR)/$(NAME)
	@echo "installed $(BINDIR)/$(NAME)"

uninstall: ## Remove it from PREFIX/bin
	rm -f $(BINDIR)/$(NAME)

spec: ## Run spec suite
	$(CRYSTAL) spec --threads $(THREADS)

check: ## Check the formatting
	$(CRYSTAL) tool format --check src spec

docs: ## Build the API reference
	$(CRYSTAL) docs src/$(NAME).cr

clean: ## Remove bin and docs
	rm -rf bin docs
