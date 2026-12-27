CRYSTAL ?= crystal
SHARDS ?= shards
THREADS ?= 2
PREFIX ?= $(HOME)/.local
DESTDIR ?=
NAME = calamus
BINDIR = $(DESTDIR)$(PREFIX)/bin

# The compilers write source paths into the program, so released ones are compiled here and not under someone's home.
RELEASE_DIR = /tmp/$(NAME)-release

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
	rm -rf $(RELEASE_DIR)
	mkdir -m700 $(RELEASE_DIR)
	cp -r shard.yml src share $(RELEASE_DIR)
	cd $(RELEASE_DIR) && $(SHARDS) build --release --no-debug $(NAME)
	@! grep -aqF "$(HOME)/" $(RELEASE_DIR)/bin/$(NAME) || { echo "the program contains paths below $(HOME)" >&2; exit 1; }
	mkdir -p bin
	install -m755 $(RELEASE_DIR)/bin/$(NAME) bin/$(NAME)
	rm -rf $(RELEASE_DIR)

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
