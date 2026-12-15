THISDIR := $(shell pwd)
OVERLAY_BIN_DIR ?= $(abspath $(ROOTDIR)/../overlay-bin)
.PHONY: all clean romfs
all:
	test -x "$(OVERLAY_BIN_DIR)/zerotier-one"
	$(CC) $(CFLAGS) -Os -o ynet-mdns ynet-mdns.c
	$(CC) $(CFLAGS) -Os -o ynet-mdns6 ynet-mdns6.c
	$(CC) $(CFLAGS) -Os -o ynet-netcheck ynet-netcheck.c
	$(CC) $(CFLAGS) -I$(STAGEDIR)/include -Os -o ynet-discovery ynet-discovery.c -L$(STAGEDIR)/lib -lcrypto
	$(STRIP) ynet-mdns ynet-mdns6 ynet-netcheck ynet-discovery
clean:
	rm -f ynet-mdns ynet-mdns6 ynet-netcheck ynet-discovery
romfs: all
	$(ROMFSINST) -p +x $(THISDIR)/ynet-discovery /usr/bin/ynet-discovery
	$(ROMFSINST) -p +x $(THISDIR)/ynet-mdns6 /usr/bin/ynet-mdns6
	$(ROMFSINST) -p +x $(THISDIR)/ynet-netcheck /usr/bin/ynet-netcheck
	$(ROMFSINST) -p +x $(THISDIR)/ynet-mdns /usr/bin/ynet-mdns
	$(ROMFSINST) -S -p +x $(OVERLAY_BIN_DIR)/zerotier-one /usr/bin/zerotier-one
	$(ROMFSINST) -p +x $(THISDIR)/ynet-overlay /usr/bin/ynet-overlay
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-cli
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-idtool
