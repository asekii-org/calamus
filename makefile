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

.PHONY: all help build release install uninstall spec check docs clean

all: help

help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "%-10s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: bin/$(NAME) ## Build bin/calamus

bin/$(NAME): $(SOURCES)
	$(SHARDS) build --release --no-debug $(NAME)
	@touch $@

# Compiles a copy, out of reach of shard.override.yml, so that the program holds the published shards.
release: ## Build bin/calamus from the published shards, for packager
	rm -rf out/release
	mkdir -p out/release bin
	cp -r shard.yml src share out/release
	cd out/release && $(SHARDS) build --release --no-debug $(NAME)
	install -m755 out/release/bin/$(NAME) bin/$(NAME)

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

clean: ## Remove bin, dist, docs and out
	rm -rf bin dist docs out
