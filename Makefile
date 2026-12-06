# calamus - specs of the library
.POSIX:

CRYSTAL = crystal

# runs the specs; unicode_width and treesitter resolve through CRYSTAL_PATH
spec:
	$(CRYSTAL) spec --threads 2

.PHONY: spec
