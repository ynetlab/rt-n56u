# Padavan MI-R4A / MI-R3G overlay integration — current operating guide

**Experimental. Source repairs are not firmware or hardware validation.** The repository owner publishes complete firmware images only after release gates pass. No component updater, external runtime install scripts, proprietary paired discovery protocol, or Hiboy update feed is included.

## Board and build policy

| Board | ZeroTier | FRPC | Firmware partition | Storage partition |
|---|---|---|---:|---:|
| MI-R4A Gigabit V1 | 1.16.2 | not included | 15,925,248 bytes | 512 KiB |
| MI-R3G V1 | 1.16.2 | 0.61.1 | 25,165,824 bytes | 4 MiB |

Source revisions: ZeroTier fe29cd88886e4f58547ba7f740b2d73eb49ab222; FRP 2a7aa69890690229f9c0e67e1d360ee094a56c84. The original Linux 3.4 kernel, Wi-Fi, PPE/HW NAT, bootloader, partition definitions and native upgrade validation remain unchanged. Hardware NAT settings are entirely native; the overlay never unloads it. Actual NAND bad blocks, partition layout, image size, runtime memory and performance must be tested. Both board templates restore the original upstream optional packages. Only HTTPS and the requested overlay components are enabled in addition to the original settings; the original R4A LRZSZ assignment whitespace is normalized. No additional packages will be disabled automatically if the image exceeds the partition.

The dedicated firmware workflow is manually triggered or explicitly requested by changing .github/build-request.txt on feature/zerotier-frp. Ordinary source pushes do not trigger it. It does not publish releases. Other pre-existing upstream workflows are unchanged. The vendor Padavan toolchain normally requires a pinned digest (repository scripts/padavan-toolchain.sha256, GitHub metadata or PADAVAN_TOOLCHAIN_SHA256). A dedicated experimental push request containing BOOTSTRAP_PADAVAN_TOOLCHAIN=1 can acquire the original upstream v1.1 archive digest without extracting or running it in the pin job. Both board jobs must match that same digest. First-use is recorded as first-use-unverified and is not publisher authentication. The observed original v1.1 archive digest is now pinned in scripts/padavan-toolchain.sha256; subsequent builds verify it and retain the first-use provenance. The bootstrap marker is removed. Do not distribute first-use artifacts as trusted releases. ZeroTier alone uses the official OpenWrt 24.10.8 MT7621 GCC 13.3.0 musl standalone toolchain candidate, SHA256 851d2bc29d29786200f83435e7b0bcc14b1beb8e096ce4c0ce070109932607ca. This does NOT replace Padavan's native compiler or kernel. A C++17 static soft-float ABI probe is required before compilation. It exercises exceptions, threads and 64-bit atomics, tests the compiler's own static exception archives when needed, and uses the successful link flags for ZeroTier. The probe and component version checks run in QEMU with the 24Kc CPU model (not proof of Linux 3.4 compatibility). The pinned ZeroTier 1.16.2 duplicate ext/ prefix in the OpenTelemetry header dependency is corrected at build time. QEMU version tests do not establish Linux 3.4 runtime compatibility. Run host-only regression checks before any firmware build:

    sh scripts/test-overlay-static.sh

Manual component build (supply a compatible, verified compiler prefix):

    ZT_CROSS_PREFIX=/path/to/mipsel-openwrt-linux-musl- bash scripts/build-overlay.sh MI-R4A
    # MI-R3G or all additionally builds FRPC using Go 1.22.12.

The build script verifies ELF32, little-endian MIPS, static linking, ZeroTier soft-float ABI and checksums. Firmware packaging must verify the exact board, all helper binaries and required applets, CRC, image length and no FRPC/FRPS on 4A; R3G includes only FRPC, not FRPS. Legacy FRP build rules for other boards are retained. Actual build remains a release gate.

## ZeroTier setup

Use Advanced settings / Tweaks / ZeroTier on a trusted LAN over HTTPS. Enable service, enter up to 16 unique 16-character Network IDs, and optionally upload a trusted Planet (1–4096 decoded bytes, strict length and padding checks; no promise of full cryptographic Planet format validation). Node identity is generated locally and never baked into the image. Preserve identity across upgrades and do not copy it between routers. The pinned upstream starts new networks with allowDefault, allowGlobal and allowDNS false; the helper enforces these settings before starting known networks and again after joining. Managed private routes are permitted; configure them in the controller. Do not use it as an exit node by default.

ZeroTier watchdog is automatic, checks process and local API on a 30-second target interval, with 15–300-second restart backoff. The native watchdog asynchronously supervises the watcher every 30 seconds. Explicit stop and shutdown block resurrection. FRPC remains independently optional. Health probes are not Internet reachability tests.

Select auto/router/side/bridge/wisp/client. Roles do not change native DHCP, WAN or wireless mode. Only-client prohibits routed, discovery and custom rule configuration. Existing healthy daemons are retained on network events where possible. Network signatures include interface addresses; notifications are nonblocking/coalesced. Route rules require explicit interfaces and canonical, nonoverlapping CIDRs. Return routes are mandatory for source preservation.

IPv4 routes.conf format:

    interface_A CIDR_A interface_B CIDR_B route|nat|homekit|miot|ssdp

route = bidirectional IPv4; nat = ZT-to-bridge initiated traffic and established/related replies (MASQUERADE, source not preserved); homekit = scoped bidirectional TCP; miot = UDP 54321 plus scoped reply traffic; ssdp = scoped TCP and UDP 1900 replies, not SSDP discovery relay. Use /32 endpoints where practical. Do not use overlapping subnets. Example (replace interfaces/addresses):

    ztabc123456 192.168.6.0/24 br0 192.168.31.0/24 nat

Custom firewall accepts restricted iptables/ip6tables INPUT and FORWARD rules and IPv4 POSTROUTING SNAT/MASQUERADE. These are explicit administrator exceptions evaluated before built-in overlay allow/deny and before the remaining native rules; do not use broad rules on untrusted networks. ACCEPT requires an explicit source and FORWARD also a destination. Only selected br and zt interfaces (or zt+ wildcard in custom rules) are allowed. No arbitrary shell, native chain deletion, or arbitrary targets. -I and -A both mean add in text order. SNAT alone does not authorize FORWARD; configure a scoped route/forward rule. Example:

    iptables -t nat -I POSTROUTING 1 -s 192.168.6.0/24 -d 192.168.31.0/24 -o br0 -j SNAT --to-source 192.168.31.1

IPv6 routes6.conf format:

    interface_A ULA/GUA_CIDR_A interface_B ULA/GUA_CIDR_B route|matter|homekit

IPv6 route rules use routable prefixes only, permit scoped ICMPv6 and Matter TCP/UDP 5540 when selected. No NAT66 in the overlay. The original NAPT66 option remains native. No automatic Thread border router or group multicast commissioning support.

## Discovery

Independent IPv4 mDNS, IPv6 mDNS and MIoT switches default off. mDNS requires at least one br and one zt interface, forwards only between these classes, and uses standard multicast, TTL/hop limit 255, framing validation, monotonic duplicate suppression and bounded per-interface rates. Only trusted networks; one reflector per LAN. Logs report repeated join/send failures with throttling. Full Bonjour legacy-unicast interoperability, link-local address translation, actual HomeKit pairing and Matter cross-site commissioning are not established.

MIoT optional classic miIO hello reflection uses UDP 54321 and explicit interface/source/destination constraints, rate limiting and loop suppression. No paired key or custom protocol. Format:

    ingress source_CIDR egress actual_egress_CIDR

An egress ZT /32 may use limited broadcast on the configured overlay interface; local bridge must match its actual configured subnet. This does not cause a remote physical LAN broadcast to enter ZeroTier automatically. The source and source port are preserved; devices require appropriate return routes. Ordinary direct-IP miIO control does not require discovery, and source NAT can be useful for devices accepting only local-subnet clients. Validate with real devices and a mixed-vendor topology. Existing pre-marker mDNS configurations remain disabled until explicitly enabled; their interface text is retained.

## FRPC (R3G only)

Configure native TOML, server/token, proxies, and TLS certificate validation. Install a trusted CA locally before entering its path. The optional local admin listener is password-protected loopback HTTP (12-character minimum password), status-only; pprof and admin reload/stop/config access are disabled. When enabled, same-port and plugin-based proxies are rejected to avoid accidental admin exposure. Ordinary HTTP/HTTPS/STCP and TCP/UDP proxies remain available subject to configuration policy. The pinned FRP version rejects routeByHTTPUser (CVE-2026-40910 affects server HTTP vhost routing in versions 0.43.0–0.68.0); use a maintained patched FRPS. CVE-2026-110619 concerns unauthenticated pprof endpoints; these are disabled in the router client. This is not a claim of a comprehensive security audit.

FRPC watchdog is separately configurable. Optional status/TCP/HTTP health checks require its watcher; a separate non-overlapping worker publishes results for the current process generation. Use server|proxy host TCP_port or http URL expected_code/2xx. HTTPS validates certificates; no redirect or proxy. Probes report failures, not automatic restarts of healthy processes. TCP reachability is not proof of registration or application/UDP health.

## Native isolation and saving

Native firewall rebuild does not stop/restart ZeroTier or return early on overlay failure. Native full/default IPv4/IPv6 filter restores include scoped zt+ fallback denies; the native rule-generation lock is shared with overlay rule installation. Reconciliation is asynchronous. Native user/opt firewall scripts may intentionally alter rules and need compatibility testing. NAPT66 FORWARD handling preserves a scoped deny with an atomic restore candidate; old iptables support and concurrent reload behavior remain test gates. The overlay never changes global hardware NAT policy.

Shared storage operations use a common lock; normal save/load scratch is separate from native HTTP backup/restore filename. A single complete archive is required and the hash is committed only after MTD write success. Destructive reset/restore/erase coordinates overlay stop before replacing node state. Overlay applies serialize with storage, back up old config and identity, and attempt rollback on failed start/save. Apply still runs synchronously and can take time on the router; UI distinguishes not applied, rollback success and incomplete recovery. On recovery failure, stop retrying and inspect local SSH, logs and private /tmp/ynet-rollback.* or /etc/storage.ynet-old. These are not power-loss atomic flash transactions. Native HTTP backup/restore still uses its original handoff path; external CLI writers and arbitrary local scripts need coordination.

## Release gates (not completed)

1. Run the host checks and verify the exact source snapshot, including every patched upstream anchor, shell syntax, C warnings and rule mocks. No current firmware or test success is claimed by merely adding tests.
2. Cross-build both boards explicitly, validate native vendor toolchain digest, soft-float ELF, helper/app links, image CRC, partition fit and recovery path. Maintain original hardware NAT, Wi-Fi and board settings. No automatic release.
3. On real Linux 3.4 routers test new/existing connections, SNAT/return routes, native firewall full/default/NAPT66 reload, IPv4/IPv6 mode changes, native ACL interaction, HW NAT-enabled WAN throughput, LAN/WAN events, repeated shutdown/restart, watchdog failure, storage concurrency, restore/rollback/flash and actual memory peaks.
4. Test HomeKit pairing and control, mDNS across mixed systems, MIoT direct IP and optional hello relay, Matter IPv6 routing limitations, FRPC registration/TLS/health, bad Planet files, web form CSRF and malformed input. Do not flash or distribute until these pass.

Previous report A01–A22 describes the earlier snapshot. Repairs address applets, board-specific CI, native firewall isolation, lifecycle and storage locking, scoped NAT/custom rules, Planet size validation, discovery and FRPC hardening, and updated docs. Remaining verification includes toolchain/old kernel compatibility, native concurrent failure paths, full protocol interoperability, synchronous UI timeout and actual resource usage; no claim that all release gates are closed.

## P1 regression policy

Native fallback rules are emitted only while the overlay owns its tunnel lifecycle, including shutdown/rebuild failure. Native rule rebuilds never run without the required lock; contention preserves existing rules and full native rebuilds are retried by the watchdog. Overlay lock waits are bounded using BusyBox-compatible nonblocking retries. Firmware flash aborts before native services stop if overlay shutdown fails; normal shutdown continues with a log. PR host regression tests simulate flash failures and restore rollback, not physical flash power-loss safety. No Hiboy migration is added.
