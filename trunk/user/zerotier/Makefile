THISDIR := $(shell pwd)
OVERLAY_BIN_DIR ?= $(abspath $(ROOTDIR)/../overlay-bin)
.PHONY: all clean romfs
all:
	test -x "$(OVERLAY_BIN_DIR)/zerotier-one"
clean:
romfs: all
	$(ROMFSINST) -p +x $(OVERLAY_BIN_DIR)/zerotier-one /usr/bin/zerotier-one
	$(ROMFSINST) -p +x $(THISDIR)/ynet-overlay /usr/bin/ynet-overlay
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-cli
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-idtool
