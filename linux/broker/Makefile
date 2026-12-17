# Builds reboot-broker.exe, the helper that runs inside the Proton prefix.
# On Arch/CachyOS: sudo pacman -S mingw-w64-gcc
MINGW_CC ?= x86_64-w64-mingw32-gcc
OUT ?= ../../gui/assets/build/reboot-broker.exe

$(OUT): reboot_broker.c
	$(MINGW_CC) -O2 -Wall -Wextra -Wno-cast-function-type -mconsole -static -s -o $@ $< -lws2_32 -lkernel32
	@echo "Built $@"

clean:
	rm -f $(OUT)

.PHONY: clean
