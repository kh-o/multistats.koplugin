VERSION := $(shell sed -n 's/.*version = "\(.*\)".*/\1/p' multistats.koplugin/_meta.lua)

.PHONY: lint test check zip clean

lint:
	luacheck -q multistats.koplugin spec tools

test:
	busted -o TAP spec

check: lint test

zip: check
	rm -rf dist && mkdir -p dist
	zip -qr dist/multistats.koplugin-v$(VERSION).zip multistats.koplugin -x '*.DS_Store'
	@echo dist/multistats.koplugin-v$(VERSION).zip

clean:
	rm -rf dist
