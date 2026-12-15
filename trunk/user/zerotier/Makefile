THISDIR := $(shell pwd)
OVERLAY_BIN_DIR ?= $(abspath $(ROOTDIR)/../overlay-bin)
.PHONY: all clean romfs
all:
	test -x "$(OVERLAY_BIN_DIR)/zerotier-one"
	$(CC) $(CFLAGS) -Os -o ynet-mdns ynet-mdns.c
	$(STRIP) ynet-mdns
clean:
	rm -f ynet-mdns
romfs: all
	$(ROMFSINST) -p +x $(THISDIR)/ynet-mdns /usr/bin/ynet-mdns
	$(ROMFSINST) -S -p +x $(OVERLAY_BIN_DIR)/zerotier-one /usr/bin/zerotier-one
	$(ROMFSINST) -p +x $(THISDIR)/ynet-overlay /usr/bin/ynet-overlay
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-cli
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-idtool
