MOON ?= $(shell command -v moon 2>/dev/null || ls -d /nix/store/*-moonbit-v*/bin/moon 2>/dev/null | head -n 1)

.PHONY: all zua wasm zua.wasm js test check fmt clean

all: zua

zua:
	$(MOON) build cmd/zua --target native --release --strip
	cp _build/native/release/build/cmd/zua/zua.exe $@

wasm: zua.wasm

zua.wasm:
	$(MOON) build cmd/zua_wasm --target wasm-gc --release
	cp _build/wasm-gc/release/build/cmd/zua_wasm/zua_wasm.wasm $@

js:
	$(MOON) build cmd/zua_wasm --target js --release

check:
	$(MOON) check --target native --deny-warn
	$(MOON) check --target wasm-gc --deny-warn
	$(MOON) check --target js --deny-warn

test: zua
	$(MOON) test --target native
	$(MOON) test --target wasm-gc
	$(MOON) test --target js
	python3 -m unittest discover -s tests -v

fmt:
	$(MOON) info
	$(MOON) fmt

clean:
	rm -rf _build zua zua.wasm
