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
