# Copyright (c) 2026 Arsene Gandote
# Use of this source code is governed by the MIT License
# that can be found in the LICENSE file.

# The commands every package of the module is tested and checked with,
# each over every package, found as the directories that hold Snello
# files: snello test and snello check take one package at a time; and
# the server's build, the binary larder at the module's root.

SNELLO ?= snello

PACKAGES = $(shell find . -name '*.snello' -not -path './.git/*' -exec dirname {} \; | sort -u)
TESTED = $(shell find . -name '*_test.snello' -not -path './.git/*' -exec dirname {} \; | sort -u)

.PHONY: build test check fmt

build:
	$(SNELLO) build ./cmd/larder

test:
	@status=0; for p in $(TESTED); do $(SNELLO) test $$p || status=1; done; exit $$status

check:
	@status=0; for p in $(PACKAGES); do $(SNELLO) check $$p || status=1; done; \
	unformatted="$$($(SNELLO) fmt -l .)"; \
	if [ -n "$$unformatted" ]; then echo "not laid out as snello fmt lays them out, make fmt fixes them:"; echo "$$unformatted"; status=1; fi; \
	exit $$status

fmt:
	$(SNELLO) fmt .
