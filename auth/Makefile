# Builds the auth redirect DLL (a fork of Sinum) with the mingw-w64 cross compiler.
#   Arch/CachyOS: sudo pacman -S --needed mingw-w64-gcc
MINGW_CXX ?= x86_64-w64-mingw32-g++
CXXFLAGS ?= -O2 -std=c++17 -Wall -Wextra -Wno-cast-function-type
LDFLAGS ?= -shared -static -s -Wl,--subsystem,windows
OUT ?= ../gui/assets/build/sinum.dll

SOURCES := src/main.cpp src/scanner.cpp
HEADERS := $(wildcard src/*.h)

$(OUT): $(SOURCES) $(HEADERS)
	@mkdir -p $(dir $(OUT))
	$(MINGW_CXX) $(CXXFLAGS) -o $@ $(SOURCES) $(LDFLAGS)

clean:
	rm -f $(OUT)

.PHONY: clean
