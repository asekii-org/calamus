# calamus - specs of the library
.POSIX:

CRYSTAL = crystal

# runs the specs; unicodeutil and treesitter resolve through CRYSTAL_PATH
spec:
	$(CRYSTAL) spec --threads 2

.PHONY: spec
