# gigachat4-server - convenience targets
#
#   make deps      install build dependencies (needs sudo)
#   make build     build llama.cpp with gigachat4 support
#   make model     download the Q4_K_M weights
#   make run       start the server in the foreground
#   make bench     smoke test + throughput
#   make install   install the systemd unit (needs sudo)
#   make scan      secret scan - run this before pushing anything
#   make lint      shellcheck + bash -n over every script

SHELL := /bin/bash
SH    := bash

.PHONY: all deps build model run bench install scan lint clean help

all: help

help:
	@sed -n '2,12p' Makefile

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

scan:
	$(SH) tools/secret-scan.sh

lint:
	@fail=0; \
	for f in scripts/*.sh install.sh tools/*.sh; do \
	  bash -n "$$f" || { echo "SYNTAX: $$f"; fail=1; }; \
	done; \
	if command -v shellcheck >/dev/null 2>&1; then \
	  shellcheck -S warning scripts/*.sh install.sh tools/*.sh || fail=1; \
	else \
	  echo "shellcheck not installed - ran 'bash -n' only"; \
	fi; \
	exit $$fail

clean:
	rm -rf build build-cuda __pycache__
