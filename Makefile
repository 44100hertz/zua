CC ?= cc
CFLAGS ?= -O2 -Wall -Wextra
LUA = vendor/lua/src
CPPFLAGS += -I$(LUA) -Ibuild -DLUA_NOCVTN2S -DLUA_NOCVTS2N
SOURCES = $(filter-out $(addprefix $(LUA)/,lua.c luac.c linit.c loadlib.c loslib.c lutf8lib.c),$(wildcard $(LUA)/*.c))
OBJECTS = $(patsubst $(LUA)/%.c,build/%.o,$(SOURCES)) build/main.o

zua: $(OBJECTS)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $^ -lm

build:
	mkdir -p $@

build/%.o: $(LUA)/%.c | build
	$(CC) $(CPPFLAGS) $(CFLAGS) -MMD -c $< -o $@

build/frontend.h: tools/embed.py $(wildcard src/*.lua) | build
	python3 tools/embed.py > $@

build/main.o: src/main.c build/frontend.h
	$(CC) $(CPPFLAGS) $(CFLAGS) -MMD -c $< -o $@

-include $(OBJECTS:.o=.d)

.PHONY: test clean
test: zua
	python3 -m unittest discover -s tests -v

clean:
	rm -rf build zua
