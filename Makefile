NVIM ?= nvim
MINI_TEST_URL = https://github.com/echasnovski/mini.test
MINI_TEST_COMMIT = e0ef84ad615f8348f451ee29b1d220cb93f6946c

.PHONY: deps test

deps: deps/mini.test

deps/mini.test:
	@mkdir -p deps
	git clone --filter=blob:none $(MINI_TEST_URL) $@
	git -C $@ checkout --quiet $(MINI_TEST_COMMIT)

test: deps
	$(NVIM) --headless --noplugin -u scripts/minimal_init.lua \
		-c "luafile scripts/run_tests.lua"
