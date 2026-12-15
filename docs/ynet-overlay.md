# MI-R4A / MI-R3G: minimal ZeroTier + FRP prototype

**Experimental; not flash-ready.** No successful cross-build, kernel-3.4 runtime or hardware test yet. Original board/kernel/Wi-Fi code is retained. Both models use the existing TUN driver. FRP client only; FRPS is off. No Hiboy scripts or runtime binary downloads. Additional optional applications are disabled in the two profiles; USB remains on for R3G. HTTPS management is enabled at compile time.

Pinned candidate sources: ZeroTier 1.14.2 (`185a3a2c76e6bf1b1c0415871f43076638eb007c`), FRP 0.61.1 (`2a7aa69890690229f9c0e67e1d360ee094a56c84`). These are compatibility candidates, not a statement that they are current or free of vulnerabilities. Check security advisories and update after compatibility testing. Verify upstream source and build environment as well.

## Build

Follow upstream README for host dependencies and source toolchain build. Supply a compatible MIPS little-endian C++17 cross compiler (prefer a static soft-float toolchain compatible with Linux 3.4; Padavan's built-in toolchain may need upgrading). Go 1.22+ is required by this FRP source; verify Linux 3.4 support before use. From repository root:

```sh
ZT_CROSS_PREFIX=/absolute/path/to/mipsel-linux-uclibc- bash scripts/build-overlay.sh
cd trunk
fakeroot ./build_firmware_modify MI-R4A
# Copy images elsewhere before clearing.
./clear_tree
fakeroot ./build_firmware_modify MI-R3G
```

Verify generated image against the exact target's firmware partition and bootloader; 16 MB total flash is not the image budget. Do not flash untested builds. This integration currently uses CLI, not a dedicated WebUI. Review generated ELF attributes, test with actual Linux 3.4 hardware, and verify image sizing, flash recovery and wireless behavior.

## ZeroTier

Services are opt-in. Use SSH on trusted LAN. The first start generates a local node identity; it is not baked into the image. Save storage after creating or changing identity and membership. Never copy identity.secret between routers.

```sh
mkdir -p /etc/storage/ynet-overlay/zt
chmod 700 /etc/storage/ynet-overlay /etc/storage/ynet-overlay/zt
# Optional: copy your own trusted planet to /etc/storage/ynet-overlay/zt/planet before start.
touch /etc/storage/ynet-overlay/zt.enabled
ynet-overlay start
ynet-overlay zt info
ynet-overlay zt join YOUR_16_HEX_NETWORK_ID
ynet-overlay zt listnetworks
mtd_storage.sh save
```

Configure managed routes in your controller. For routed IPv4 LAN access only, create route.conf with one line, using real interface name and CIDRs:

```text
ztXXXXXXXX 192.168.6.0/24 192.168.32.0/24 route
```

Use `nat` instead of `route` only if the LAN side needs source NAT for ZeroTier-initiated connections. By default no additional forwarding or INPUT rules are installed. The helper does not open router management to the overlay. Check the actual LAN bridge name (expected br0), firewall rules, source routing, AP mode behavior and return routes. Apply with `ynet-overlay firewall`, then save storage. IPv6 overlay forwarding, multiple scoped rules and automatic recovery are not implemented in this prototype.

## FRP client

Create /etc/storage/ynet-overlay/frpc.toml with your own server and authentication settings; never commit tokens. Example skeleton (not usable until customized):

```toml
serverAddr = "frp.example.invalid"
serverPort = 7000
auth.method = "token"
auth.token = "REPLACE_LOCALLY"
transport.tls.enable = true
# Configure transport.tls.trustedCaFile and serverName for verified TLS.
```

Add only the proxies you intend to expose; prefer authenticated destinations and verify the server certificate. Then:

```sh
chmod 600 /etc/storage/ynet-overlay/frpc.toml
touch /etc/storage/ynet-overlay/frpc.enabled
ynet-overlay start
ynet-overlay status
mtd_storage.sh save
```

To disable a service remove its enabled marker, stop and start remaining services, and save storage. Save configuration manually rather than continually writing flash. Do not flash a firmware until the build and target-specific recovery checks are complete.
