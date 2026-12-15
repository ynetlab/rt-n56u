# Native overlay management (experimental)

Pages: Advanced settings / Tweaks / ZeroTier and FRP. Both pages require a safe authenticated login; writes are POST-only with an unpredictable CSRF token. Configuration is local, disabled by default. Enable separate service watchdogs if desired. The FRP editor accepts native TOML; the helpers generate TLS+CA server settings and TCP/UDP proxy entries. Custom Planet upload is bounded to 4096 bytes; the user must verify authenticity. The status view does not intentionally show credentials. Applying either page restarts both services; remote access may be temporarily lost. An interrupted storage transaction can leave a partial config: use local SSH recovery. There is no automatic rollback.

## Site routing

Each rule in /etc/storage/ynet-overlay/routes.conf:
```
interface_A subnet_A interface_B subnet_B route|nat
```
For example at site A:
```
br0 192.168.0.0/24 ztabc123456 192.168.31.0/24 route
br0 192.168.0.0/24 ztabc123456 192.168.32.0/24 route
br0 192.168.0.0/24 ztabc123456 192.168.6.0/24 route
```
At site B and C use their own LAN and remote CIDRs. Configure the controller's managed routes via each site's unique ZeroTier IP. LAN default gateways must have return routes to other networks via their local ZeroTier router if that router is not itself the gateway. Subnets cannot overlap. IPv4 only; explicit bidirectional FORWARD rules, no blanket INPUT allow, NAT is opt-in for overlay-to-LAN and uses a reserved packet mark. Check existing mark use and verify ACL enforcement with native hardware NAT enabled and disabled; the normal overlay lifecycle never changes hardware offload settings. AP mode forwarding requires IP forwarding and return routes, not verified. For hub transit use explicit zt-to-zt routes; the same interface is allowed. Router management itself is not opened by the rules.

## Discovery

Optional IPv4 multicast-only mDNS reflector, UDP 5353, TTL 255, selected interfaces, with bounded duplicate suppression and no zt-to-zt relay. Use one reflector per LAN on a trusted multicast-enabled overlay. It is not a complete Bonjour implementation: no IPv6, legacy unicast replies, or all QU semantics; test real HomeKit controllers. It does not bridge LANs. HAP traffic uses the actual accessory TCP port and needs routed reachability. Do not expose HomeKit pairing or router administration to untrusted networks.

MIoT local unicast control (often UDP 54321) is allowed by the explicit subnet pairs; use real device IP, token and compatible integration. Broadcast discovery, SSDP, Matter/Thread IPv6 discovery, and non-IP device protocols are not relayed. These need protocol-specific support and testing.

## Validation before flashing

1. Cross-compile and verify MIPS ABI, exact firmware partition budget, and recovery image on both models.
2. Validate POST authorization, CSRF, invalid CIDR, duplicate rules, config persistence, Planet, FRP verify, and input/output firewall policies.
3. Verify A->B, B->A, A->C, C->A, B->C, C->B, source IP retention, optional NAT and firewall reload; test denied WAN and unrelated subnets. Check mark conflicts, rp_filter, and offload.
4. Kill ZeroTier and FRPC separately; check independent recovery and no restart when disabled. Simulate network disconnect and reconnect; process watchdog is not a connectivity guarantee.
5. Test mDNS service discovery, HomeKit pairing/control and MIoT unicast. Check memory and CPU under multicast load.

No successful build or runtime verification is claimed.

## Hardened routing presets and watchdogs

`route`: all IPv4 protocols in both directions; `nat`: overlay-to-LAN source NAT; `homekit`: bidirectional TCP (all TCP, restrict endpoints to /32); `miot`: UDP 54321 and established UDP replies. mDNS relay is separately enabled. Unmatched ZeroTier forwarding and new router INPUT are denied; IPv6 overlay forwarding is denied while enabled. The two services now apply independently. ZeroTier watchdog checks process and local API, restarting after three failed local API checks or a dead process. FRPC watchdog checks process only. Both run every 30 seconds. If firewall setup fails, ZeroTier is stopped. No runtime/build verification has been completed.

## GitHub Actions build

Workflow `.github/workflows/build-padavan.yml` builds MI-R4A and MI-R3G in separate jobs on pushes to the development branch; manually dispatchable after the workflow is available in GitHub. Firmware artifacts are experimental, uploaded only after ROMFS checks, image CRC and partition-size validation. Each job uploads logs even if it fails. The vendor kernel uses the upstream v1.1 Padavan binary toolchain for this first CI attempt; the digest is checked when provided by GitHub or the repository Actions variable `PADAVAN_TOOLCHAIN_SHA256`, otherwise recorded with an explicit unverified-toolchain warning. This is not a fully source-reproducible toolchain. ZeroTier uses Ubuntu's static MIPS cross compiler; FRPC uses Go 1.22.12. The source revisions remain pinned. QEMU user-mode smoke tests use the runner kernel and cannot prove compatibility with Linux 3.4 or actual router hardware. Do not flash untested artifacts. No releases are published automatically.

## Router / side gateway / AP / WISP support

The ZeroTier role selector is independent of Padavan's operating mode. Auto reports bridge for sw_mode=3, WISP for apcli uplink, side for a bridge default route otherwise router; manually select side if the topology cannot be inferred. Router/side/bridge/WISP use the same explicit interface-and-CIDR rules, not a blanket LAN trust rule. Client-only rejects configured forwarding or mDNS; IPv4 forwarding remains controlled by the underlying firmware for non-overlay traffic. No automatic changes to DHCP, DNS, gateway or native WAN configuration. AP LAN DHCP bound, lease loss, manual LAN setup, LAN restart, WAN up/down and WAN DNS renew trigger serialized reconciliation. Watchdogs also sample actual default route and LAN/DNS changes. A default route is not proof of Internet access; local-only FRP servers are allowed. Existing healthy daemons are retained through disconnect; FRPC/ZeroTier handle transport reconnection themselves. Failed restart attempts back off up to 300 seconds. Explicit stop suppresses network-event resurrection. Fixed subnet ACLs are not silently broadened on DHCP subnet changes; edit rules and controller routes when a subnet changes. Upstream static return routes remain mandatory for full source-preserving mutual access. Verify WISP and AP modes with physical devices. This does not verify FRP server/proxy reachability or actual remote peer connectivity.

### AP forwarding lifecycle and independent failure recovery

The plugin records when it changes IPv4 forwarding from 0 to 1 in actual Padavan AP mode, and restores it when stopped, client-only, or on rule-install failure. If the native mode is changed to router, the plugin will not turn forwarding off. This is best-effort ownership: other custom services changing the same sysctl concurrently must be coordinated. ZeroTier initialization has bounded local API calls and a ready marker; failed network membership setup stops the daemon rather than treating a half-started process as healthy. FRPC event processing continues even if ZeroTier firewall installation fails. Network events do not restart explicitly stopped services. No hardware or full image build has been performed.

## IPv6, Matter and FRP endpoint probes

Explicit IPv6 subnet pairs in routes6.conf: interface_A ULA/GUA_prefix_A interface_B ULA/GUA_prefix_B route|matter|homekit. No NAT66 or automatic default route. Matter mode permits TCP/UDP 5540, established replies and scoped ICMPv6. Enable IPv6 mDNS independently, using the selected interfaces. IPv6 forwarding ownership and RA acceptance are restored on stop when changed by the plugin; verify native IPv6 behavior in every operating mode. This is routed IP support, not a Thread border router or guarantee of cross-site Matter commissioning, link-local addresses, group multicast, BLE or Thread mesh support. Configure reachable ULA/GUA addresses, return routes, and controller routes.
FRP health config lines: server|proxy hostname TCP_port. Optional watchdog probes test TCP connect to server and mapped ports; they do not prove authentication, proxy application health or UDP reachability. Failure is reported, not used to restart healthy processes. Native FRP proxy healthCheck configuration remains available in TOML. Use a remote external monitor if hairpin NAT is unavailable. No build or runtime verification in this phase.

### Native FRP proxy state and application probes

Optional frp-status.enabled uses the upstream FRPC status CLI with local config and a bounded timeout. Configure webServer.addr = "127.0.0.1", port, username and strong password in TOML. The source-build script applies a small fail-closed patch to the pinned upstream FRP to reject non-loopback admin listeners and missing/short credentials in verify, run and admin commands. This patch is not compiled in this phase. Do not proxy the admin port. HTTP probes: http URL expected_status (e.g. 200 or 2xx), no redirects, no proxy, normal certificate verification for HTTPS. HTTP result is separate from TCP endpoint and registered proxy state. Use no credentials in probe URLs. These are monitoring checks; failed probes do not trigger unnecessary FRPC restarts. UDP and non-HTTP application-level probes require an external protocol-aware checker. The router-origin probe can differ from an external client due to NAT hairpin, DNS or source ACL.

## Bug-fix phase (no build yet)

Updates are whole-firmware releases published by the repository owner. No component update center, runtime updater, or Hiboy update feed is included. Current overlay pins are ZeroTier 1.16.2 and FRPC 0.61.1 (R3G only). Configuration apply now uses a serialized local transaction with a private backup and attempts to restore old config and node state on write/start failure; a failed rollback retains the backup in /tmp/ynet-rollback.*. This is not power-loss atomic flash or a guarantee of successful rollback. Native firewall rebuild quiesces ZeroTier and discovery processes, resumes after native hooks; plugin-only reload uses a temporary deny chain. Native concurrent events and all alternative firewall reset paths must be validated on hardware. IPv4 rp_filter values are restored when still owned; IPv6 forwarding ownership tracks native mode/service. HomeKit mDNS duplicate suppression distinguishes ingress interface and allows normal same-interface retransmission after 150ms; reflected duplicates are suppressed for 1.5s. Legacy unicast mDNS, address rewriting and full Bonjour interoperability are still outside this implementation. Hardware NAT bypass, actual MIPS ABI/kernel compatibility and firmware size remain release gates.

### Hardware NAT policy

Hardware NAT policy is owned entirely by native Padavan, including its existing router/AP mode and NVRAM settings. Starting, stopping, monitoring or reloading ZeroTier does not load/unload hw_nat or suppress native loading. The original PPE driver registers physical Ethernet/Wi-Fi ports, not ZeroTier TAP devices, and requires valid FoE metadata before binding. This supports native coexistence but does not establish that every overlay flow is excluded from offload on hardware. Keep the existing overlay firewall, scoped NAT and temporary deny guards. Before release, test new and established IPv4/IPv6 overlay flows, ACL changes under load, SNAT, routed access and concurrent ordinary WAN throughput with native hardware NAT enabled. If an actual bypass is found, fix only the affected path; do not silently disable the entire hardware engine.

### Mixed-vendor ZeroTier networks

The proprietary paired MIoT/SSDP discovery relay is removed entirely, including its shared keys, UDP 45431 listener, firewall exceptions and web settings. Old experimental discovery.conf files are ignored. Standard ZeroTier IPv4/IPv6 routed access, MIoT unicast UDP 54321, SSDP reply/TCP ACLs and standard IPv4/IPv6 mDNS reflection remain. No matching firmware or application-layer pairing is required for routed communication. mDNS across remote physical LANs still requires a compatible reflector or gateway at each relevant boundary, and ZeroTier multicast permission. Directed/limited broadcast discovery is not automatically relayed. No proprietary discovery dependency; hardware NAT follows native Padavan policy (see above). No firmware build or runtime tests performed.

### Board variants and optional discovery/custom rules

ZeroTier 1.16.2 is pinned to fe29cd88886e4f58547ba7f740b2d73eb49ab222, OTEL disabled. FRPC remains 0.61.1; MI-R4A excludes FRPC/FRPS and its management page, MI-R3G retains FRPC. IPv4 and IPv6 mDNS each have an explicit opt-in; existing interface strings do not implicitly enable IPv4 mDNS. MIoT discovery is independently opt-in: `ingress source_CIDR egress actual_egress_CIDR` lines, e.g. `ztabcdef123 192.168.6.0/24 br0 192.168.31.0/24`. It reflects only classic miIO hello broadcast or targeted hello to the local ZT address, preserving original source; no paired custom protocol. Explicit source/egress whitelist and return routes are required. Remote LAN broadcasts must reach ZT first via a compatible gateway; normal direct-IP control is independent. Custom firewall accepts restricted iptables/ip6tables INPUT/FORWARD and IPv4 POSTROUTING SNAT/MASQUERADE commands, no shell evaluation, in user text order before built-in allow rules/default deny. IPv4 NAT commands use an overlay ingress mark. Configuration applies transactionally; kernel rule errors trigger attempted rollback. No compilation/runtime validation performed.

For the R4A source build, run `scripts/build-overlay.sh MI-R4A` to build only ZeroTier and avoid the Go toolchain; `MI-R3G` or `all` builds both. The firmware template, web menu and FRPC backend are independently gated; a stale host-side FRPC artifact is not installed on R4A. The MIoT and mDNS startup checks now detect immediate process exit during configuration application. These are source changes only; no compilation or actual network testing has been performed.

### Automatic ZeroTier watchdog

The ZeroTier watchdog follows the active enabled service automatically; no separate web option or required `zt.watchdog` file. Old marker files are ignored. Explicit stop cancels monitoring, including network-event retries. FRPC retains its separate setting on MI-R3G. Watchdog startup is attempted even when initial ZeroTier startup fails. No firmware build or runtime tests have been performed.
