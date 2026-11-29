# gigachat4-server - convenience targets
#
#   make deps       install build dependencies (needs sudo)
#   make build      build llama.cpp with gigachat4 support
#   make model      download the Q4_K_M weights
#   make run        start the server in the foreground
#   make bench      smoke test + throughput
#   make install    install the systemd unit (needs sudo)
#   make uninstall  remove it again (needs sudo; keeps the weights)
#   make scan       secret scan - run this before pushing anything
#   make lint       shellcheck + bash -n over every script
#   make clean      remove local build trees

SHELL := /bin/bash
SH    := bash

.PHONY: all deps build model run bench install uninstall scan lint clean help

all: help

help:
	@sed -n '2,13p' Makefile

deps:
	sudo $(SH) scripts/01-install-deps.sh

build:
	$(SH) scripts/02-build-llama.sh

model:
	$(SH) scripts/03-download-model.sh

run:
	$(SH) scripts/04-run.sh

bench:
	$(SH) scripts/05-bench.sh

install:
	sudo $(SH) install.sh

# Mirror of install.sh: unit, dirs, user, container, image. The 23 GB weights
# and the API key are kept/backed up. `make uninstall ARGS=--purge-model` also
# deletes the weights.
uninstall:
	sudo $(SH) uninstall.sh $(ARGS)

scan:
	$(SH) tools/secret-scan.sh

lint:
	@fail=0; \
	for f in scripts/*.sh install.sh uninstall.sh run-container.sh test-container.sh test-uninstall.sh tools/*.sh; do \
	  bash -n "$$f" || { echo "SYNTAX: $$f"; fail=1; }; \
	done; \
	if command -v shellcheck >/dev/null 2>&1; then \
	  shellcheck -S warning scripts/*.sh install.sh uninstall.sh run-container.sh test-container.sh test-uninstall.sh tools/*.sh || fail=1; \
	else \
	  echo "shellcheck not installed - ran 'bash -n' only"; \
	fi; \
	exit $$fail

clean:
	rm -rf build build-cuda __pycache__
