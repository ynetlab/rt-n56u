THISDIR := $(shell pwd)
OVERLAY_BIN_DIR ?= $(abspath $(ROOTDIR)/../overlay-bin)
.PHONY: all clean romfs
all:
	cd "$(OVERLAY_BIN_DIR)" && sha256sum -c SHA256SUMS
	test -x "$(OVERLAY_BIN_DIR)/zerotier-one"
	$(CC) $(CFLAGS) -Os -o ynet-mdns ynet-mdns.c -lrt
	$(CC) $(CFLAGS) -Os -o ynet-mdns6 ynet-mdns6.c -lrt
	$(CC) $(CFLAGS) -Os -o ynet-netcheck ynet-netcheck.c
	$(CC) $(CFLAGS) -Os -o ynet-miot ynet-miot.c -lrt
	$(STRIP) ynet-mdns ynet-mdns6 ynet-netcheck ynet-miot
clean:
	rm -f ynet-mdns ynet-mdns6 ynet-netcheck ynet-miot
romfs: all
	$(ROMFSINST) -p +x $(THISDIR)/ynet-miot /usr/bin/ynet-miot
	$(ROMFSINST) -p +x $(THISDIR)/ynet-mdns6 /usr/bin/ynet-mdns6
	$(ROMFSINST) -p +x $(THISDIR)/ynet-netcheck /usr/bin/ynet-netcheck
	$(ROMFSINST) -p +x $(THISDIR)/ynet-mdns /usr/bin/ynet-mdns
	$(ROMFSINST) -S -p +x $(OVERLAY_BIN_DIR)/zerotier-one /usr/bin/zerotier-one
	$(ROMFSINST) -p +x $(THISDIR)/ynet-overlay /usr/bin/ynet-overlay
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-cli
	ln -sf zerotier-one $(ROMFSDIR)/usr/bin/zerotier-idtool
