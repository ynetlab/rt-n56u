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
At site B and C use their own LAN and remote CIDRs. Configure the controller's managed routes via each site's unique ZeroTier IP. LAN default gateways must have return routes to other networks via their local ZeroTier router if that router is not itself the gateway. Subnets cannot overlap. IPv4 only; explicit bidirectional FORWARD rules, no blanket INPUT allow, NAT is opt-in for overlay-to-LAN and uses a reserved packet mark. Check existing mark use and hardware NAT bypass; disable hardware offload for validation. AP mode forwarding requires IP forwarding and return routes, not verified. For hub transit use explicit zt-to-zt routes; the same interface is allowed. Router management itself is not opened by the rules.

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

## Paired-site MIoT / SSDP discovery

Optional discovery.conf, one line per paired remote site (maximum eight): local_bridge local_IPv4_CIDR zt_interface remote_ZT_IP remote_LAN_CIDR miot|ssdp|both. At the opposite site swap LAN CIDRs, use its interface and the original router's ZT address. Both routers must have the feature enabled. The C relay listens for exact 32-byte miIO discovery hello or SSDP M-SEARCH only, encapsulates requests to a configured peer on UDP 45431, verifies incoming interface, peer IPv4, source subnet and payload, then emits the original source IPv4/port on the local LAN. It checks the local LAN address and mask and rate-limits per peer. No WAN listener permission, generic broadcast forwarding, automatic peer discovery, notifications, or arbitrary request payload. Use trusted ZeroTier network and source-IP anti-spoofing flow rules; the relay does not add its own cryptographic authentication. Devices reply directly using routed unicast, so both sites must have controller managed routes and LAN return routes. NAT mode is not compatible with this discovery design. For SSDP the optional ACL permits TCP and source UDP 1900 responses to ephemeral ports; other device source ports need explicit scoped route ACL. MIoT supports classic miIO hello, not every MIoT device or vendor-specific discovery variant. No build/runtime validation in this phase.

### Native FRP proxy state and application probes

Optional frp-status.enabled uses the upstream FRPC status CLI with local config and a bounded timeout. Configure webServer.addr = "127.0.0.1", port, username and strong password in TOML. The source-build script applies a small fail-closed patch to the pinned upstream FRP to reject non-loopback admin listeners and missing/short credentials in verify, run and admin commands. This patch is not compiled in this phase. Do not proxy the admin port. HTTP probes: http URL expected_status (e.g. 200 or 2xx), no redirects, no proxy, normal certificate verification for HTTPS. HTTP result is separate from TCP endpoint and registered proxy state. Use no credentials in probe URLs. These are monitoring checks; failed probes do not trigger unnecessary FRPC restarts. UDP and non-HTTP application-level probes require an external protocol-aware checker. The router-origin probe can differ from an external client due to NAT hairpin, DNS or source ACL.

## Bug-fix phase (no build yet)

Updates are whole-firmware releases published by the repository owner. No component update center, runtime updater, or Hiboy update feed is included. Overlay version pins remain ZeroTier 1.14.2 and FRPC 0.61.1. Configuration apply now uses a serialized local transaction with a private backup and attempts to restore old config and node state on write/start failure; a failed rollback retains the backup in /tmp/ynet-rollback.*. This is not power-loss atomic flash or a guarantee of successful rollback. Native firewall rebuild quiesces ZeroTier and discovery processes, resumes after native hooks; plugin-only reload uses a temporary deny chain. Native concurrent events and all alternative firewall reset paths must be validated on hardware. IPv4 rp_filter values are restored when still owned; IPv6 forwarding ownership tracks native mode/service. HomeKit mDNS duplicate suppression distinguishes ingress interface and allows normal same-interface retransmission after 150ms; reflected duplicates are suppressed for 1.5s. Legacy unicast mDNS, address rewriting and full Bonjour interoperability are still outside this implementation. Hardware NAT bypass, actual MIPS ABI/kernel compatibility and firmware size remain release gates.

### Discovery authentication and hardware NAT policy

Discovery protocol YN02 supersedes YN01. Each discovery.conf line MUST append a 64-hex-character random shared key, identical on both paired routers. Generate on a trusted computer with openssl rand -hex 32; keep it private. The relay uses HMAC-SHA256, a random nonce, and a +/-60-second wall-clock window; a bounded in-memory replay cache refuses duplicate nonces and fails closed when full. Time synchronization is required; cache does not survive daemon restart, so a captured packet can potentially replay inside the time window after restart. This protects against unauthenticated packet injection but does not make a trusted peer or its LAN trustworthy; keep ZeroTier flow rules and peer/source restrictions. Old discovery configurations must be updated on both routers; no automatic migration to an insecure mode. Existing OpenSSL dependency (HTTPS enabled on both boards) is reused. Hardware NAT is conservatively unloaded while ZeroTier is active and known native load paths check the active marker. Native NVRAM setting is not changed; after stopping ZeroTier the original offload policy can resume on the next native network reconfiguration or reboot. WAN throughput may be reduced while ZeroTier runs. Other load paths, hardware offload and the crypto link need hardware/build verification.
