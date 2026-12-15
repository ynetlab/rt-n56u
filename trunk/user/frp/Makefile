# Binaries must be built locally with scripts/build-overlay.sh.
OVERLAY_BIN_DIR ?= $(abspath $(ROOTDIR)/../overlay-bin)
.PHONY: all clean romfs
all:
ifeq ($(CONFIG_FIRMWARE_INCLUDE_FRPC),y)
	test -x "$(OVERLAY_BIN_DIR)/frpc"
endif
ifeq ($(CONFIG_FIRMWARE_INCLUDE_FRPS),y)
	test -x "$(OVERLAY_BIN_DIR)/frps"
endif
clean:
romfs: all
ifeq ($(CONFIG_FIRMWARE_INCLUDE_FRPC),y)
	$(ROMFSINST) -S -p +x $(OVERLAY_BIN_DIR)/frpc /usr/bin/frpc
endif
ifeq ($(CONFIG_FIRMWARE_INCLUDE_FRPS),y)
	$(ROMFSINST) -S -p +x $(OVERLAY_BIN_DIR)/frps /usr/bin/frps
endif
