#!/bin/sh
# Real bridge/netfilter regression for the MT7612E MAT receive failure.
# A raw Ethernet broadcast carrying a unicast IPv4 destination models the
# driver's output. This does not emulate the physical radio or its firmware.
set -eu
cd "$(dirname "$0")/.."
EBTABLES_BIN=${EBTABLES_BIN:-ebtables-legacy}
export EBTABLES_BIN
command -v "$EBTABLES_BIN" >/dev/null
tmp=$(mktemp -d)
router=ynet-matr-$$
peer=ynet-matp-$$
lan=ynet-matl-$$
wired=ynet-matw-$$
cleanup() {
    for ns in "$router" "$peer" "$lan" "$wired"; do
        ip netns del "$ns" 2>/dev/null || :
    done
    rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
for ns in "$router" "$peer" "$lan" "$wired"; do
    ip netns add "$ns"
    ip -n "$ns" link set lo up
done
ip link add apclii0 type veth peer name matlan0
ip link set apclii0 netns "$router"
ip link set matlan0 netns "$lan"
ip link add matwired0 type veth peer name matlan1
ip link set matwired0 netns "$router"
ip link set matlan1 netns "$wired"
ip link add ztmat0 type veth peer name matpeer0
ip link set ztmat0 netns "$router"
ip link set matpeer0 netns "$peer"
ip -n "$router" link add br0 type bridge
ip -n "$router" link set br0 address 02:11:22:33:44:55
for i in apclii0 matwired0; do
    ip -n "$router" link set "$i" master br0
    ip -n "$router" link set "$i" up
done
ip -n "$router" addr add 192.168.32.151/24 dev br0
ip -n "$router" link set br0 up
ip -n "$router" addr add 192.168.6.31/24 dev ztmat0
ip -n "$router" link set ztmat0 up
ip -n "$lan" addr add 192.168.32.1/24 dev matlan0
ip -n "$lan" link set matlan0 up
ip -n "$wired" link set matlan1 up
ip -n "$peer" addr add 192.168.6.22/24 dev matpeer0
ip -n "$peer" link set matpeer0 up
for addr in 192.168.31.125 192.168.0.106 192.168.13.125 192.168.31.255; do
    ip -n "$peer" addr add "$addr/32" dev lo
done
for net in 192.168.31.0/24 192.168.0.0/24 192.168.13.0/24; do
    ip -n "$router" route add "$net" via 192.168.6.22 dev ztmat0
done
ip -n "$peer" route add 192.168.32.0/24 via 192.168.6.31 dev matpeer0
ip -n "$lan" route add 192.168.31.0/24 via 192.168.32.151 dev matlan0
ip -n "$lan" route add 192.168.0.0/24 via 192.168.32.151 dev matlan0
ip netns exec "$router" sysctl -qw net.ipv4.ip_forward=1
# Reproduce the user's bridge-nf-call-iptables=0; normal L3 filter still runs.
if ip netns exec "$router" test -e /proc/sys/net/bridge/bridge-nf-call-iptables; then
    ip netns exec "$router" sysctl -qw net.bridge.bridge-nf-call-iptables=0
fi
sed '/^case "${1:-}" in/,$d' trunk/user/zerotier/ynet-overlay > "$tmp/overlay"
mkdir "$tmp/conf" "$tmp/run"
printf 'bridge\n' > "$tmp/conf/profile.conf"
printf '%s\n' \
    'br0 192.168.32.0/24 ztmat0 192.168.31.0/24 route' \
    'ztmat0 192.168.0.0/24 br0 192.168.32.0/24 route' \
    'br0 192.168.32.0/24 ztmat0 192.168.6.0/24 nat' \
    > "$tmp/conf/routes.conf"
cat > "$tmp/ctl" <<'SH'
set -eu
. "$1/overlay"
conf="$1/conf"; run="$1/run"
# Test the legacy API, not the nft translation of ebtables.
ebtables() { "$EBTABLES_BIN" "$@"; }
nvram() { echo 0; }
restore6() { :; }
restore_forwarding() { :; }
relax_iface() { :; }
relax_rpf() { :; }
mat_partial_failure() {
    ebtables() {
        case " $* " in *" -j redirect "*) echo "injected MAT install failure" >&2; return 1;; esac
        "$EBTABLES_BIN" "$@"
    }
    mat_reconcile
}
shift
"$@"
SH
ctl() { ip netns exec "$router" sh "$tmp/ctl" "$tmp" "$@"; }
eb() { ip netns exec "$router" "$EBTABLES_BIN" -t nat "$@"; }
ipt() { ip netns exec "$router" iptables "$@"; }
peeript() { ip netns exec "$peer" iptables "$@"; }
ctl mat_modules
# RETURN on an actual built-in chain must remain invalid; custom-chain
# RETURN is exercised below via the exact bundled ebtables binary.
if eb -A PREROUTING -i apclii0 -p 0x0800 -j redirect --redirect-target RETURN; then
    echo "Unexpected base-chain redirect RETURN acceptance" >&2
    exit 1
fi
# Retain an unrelated native rule through install/rebuild/disable.
eb -A PREROUTING -p 0x0806 -j ACCEPT
ctl mat_plan > "$tmp/plan"
printf '%s\n' 'apclii0 192.168.32.0/24 192.168.0.0/24' 'apclii0 192.168.32.0/24 192.168.31.0/24' > "$tmp/expected"
diff -u "$tmp/expected" "$tmp/plan"
ctl mat_broadcast 192.168.31.0/24 | grep -Fx '192.168.31.255/32'
test -z "$(ctl mat_broadcast 192.168.31.124/31)"
test -z "$(ctl mat_broadcast 192.168.31.125/32)"
# Count exactly delivered IPv4 packets at the remote end; source IP must
# remain 192.168.32.1. UDP ports identify independent test cases.
for port in 19001 19002 19003 19004 19005 19006 19007 19008 19009 19010 19011; do
    peeript -t mangle -A PREROUTING -s 192.168.32.1 -p udp --dport "$port"
done
cat > "$tmp/send.py" <<'PY'
import socket, struct, sys
dev, mac, src, dst, port = sys.argv[1:]
port = int(port)
def checksum(data):
    n = sum(struct.unpack("!%dH" % (len(data)//2), data))
    while n >> 16:
        n = (n & 0xffff) + (n >> 16)
    return ~n & 0xffff
with socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)) as s:
    # Protocol zero can transmit but never receives; use ETH_P_ALL.
    s.bind((dev, 3))
    smac = s.getsockname()[4]
    payload = b"ynet-mat"
    if port:
        body = struct.pack("!HHHH", 38000, port, 8+len(payload), 0) + payload
        protocol = 17
    else:
        # A real ICMP request and reply (not merely a forwarded counter).
        body = struct.pack("!BBHHH", 8, 0, 0, 0x2719, 1) + payload
        body = body[:2] + struct.pack("!H", checksum(body)) + body[4:]
        protocol = 1
    hdr = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20+len(body), port, 0,
                      64, protocol, 0, socket.inet_aton(src), socket.inet_aton(dst))
    hdr = hdr[:10] + struct.pack("!H", checksum(hdr)) + hdr[12:]
    frame = bytes.fromhex(mac.replace(":", "")) + smac + b"\x08\x00" + hdr + body
    s.send(frame)
    if not port:
        import time
        end = time.monotonic() + 3
        while True:
            s.settimeout(max(0.01, end - time.monotonic()))
            pkt = s.recv(2048)
            if (len(pkt) >= 42 and pkt[12:14] == b"\x08\x00"
                and pkt[23] == 1 and pkt[26:30] == socket.inet_aton(dst)
                and pkt[30:34] == socket.inet_aton(src)
                and pkt[34:36] == b"\x00\x00"
                and pkt[38:42] == b"\x27\x19\x00\x01"):
                print("ICMP round trip", src, dst)
                break
            if time.monotonic() >= end:
                raise TimeoutError("no matching ICMP echo reply")
PY
send() { ip netns exec "$lan" python3 "$tmp/send.py" "$@"; }
broadcast() { send matlan0 ff:ff:ff:ff:ff:ff 192.168.32.1 "$1" "$2"; }
unicast() { send matlan0 02:11:22:33:44:55 192.168.32.1 "$1" "$2"; }
count() { peeript -t mangle -nvxL PREROUTING | awk -v port="dpt:$1" 'index($0,port){print $1}'; }
expect() {
    sleep 1
    result=$(count "$1")
    if [ "$result" != "$2" ]; then
        echo "port $1: expected $2 received $result"
        eb -L --Lc; ipt -nvxL FORWARD; peeript -t mangle -nvxL PREROUTING
        exit 1
    fi
}
# Prove the old path fails with the same broadcast destination MAC.
broadcast 192.168.31.125 19001
expect 19001 0
# Failure after chain creation must roll back only our own rules, and leave
# the ZT management/IP firewall path usable.
ctl mat_partial_failure
test -f "$tmp/run/mat.error"
grep -F "injected MAT install failure" "$tmp/run/mat.install.log"
test ! -f "$tmp/run/mat.owned"
if eb -L YNET_ZT_MAT >/dev/null 2>&1; then exit 1; fi
ctl install_rules
test -f "$tmp/run/mat.plan"
test ! -f "$tmp/run/mat.error"
ctl mat_intact "$(cat "$tmp/plan")"
eb -L YNET_ZT_MAT | grep -F 'policy: RETURN'
# A native rule appended later must still see the corrected frame.
eb -A PREROUTING -p 0x0800 --ip-dst 192.168.31.125 -j ACCEPT
broadcast 192.168.31.125 19002
expect 19002 1
eb -L PREROUTING --Lc | grep -E -- '--ip-dst 192\.168\.31\.125(\/32)? -j ACCEPT , pcnt = 1 '
eb -D PREROUTING -p 0x0800 --ip-dst 192.168.31.125 -j ACCEPT
broadcast 192.168.0.106 19003
expect 19003 1
# Count both sides of the real ICMP round trip to aid diagnosis if it fails.
peeript -t mangle -A PREROUTING -s 192.168.32.1 -p icmp
peeript -t mangle -A OUTPUT -d 192.168.32.1 -p icmp
for dst in 192.168.31.125 192.168.0.106; do
    if ! broadcast "$dst" 0; then
        echo "ICMP round trip failed for $dst"
        eb -L --Lc
        ipt -nvxL YNET_ZT_FWD
        peeript -t mangle -nvxL PREROUTING
        peeript -t mangle -nvxL OUTPUT
        ip -n "$router" neigh show
        ip -n "$peer" route show
        exit 1
    fi
done
unicast 192.168.31.125 19004
expect 19004 1
broadcast 192.168.13.125 19005
expect 19005 0
ip netns exec "$wired" python3 "$tmp/send.py" matlan1 ff:ff:ff:ff:ff:ff 192.168.32.1 192.168.31.125 19006
expect 19006 0
broadcast 192.168.31.255 19007
expect 19007 0
# Wrong source must not be redirected, even if routed to an allowed destination.
# Count at peer with the wrong source explicitly (other counters are source-scoped).
peeript -t mangle -A PREROUTING -s 192.168.99.1 -p udp --dport 19008
send matlan0 ff:ff:ff:ff:ff:ff 192.168.99.1 192.168.31.125 19008
sleep 1
test "$(count 19008 | sort -u)" = 0
# Even corrected frames must pass the ordinary ZT IP firewall.
ipt -I YNET_ZT_FWD 1 -i br0 -o ztmat0 -d 192.168.31.125 -p udp --dport 19009 -j DROP
broadcast 192.168.31.125 19009
expect 19009 0
# Detect a native flush and repair without stopping ZT or touching native rules.
# Even deletion of a single exclusion must be detected.
eb -D YNET_ZT_MAT 1
if ctl mat_intact; then exit 1; fi
ctl mat_reconcile
ctl mat_intact
eb -F YNET_ZT_MAT
ctl mat_reconcile
broadcast 192.168.31.125 19010
expect 19010 1
# Withdrawal of the actual managed route also withdraws the matching
# correction; a narrower real route only enables the overlapping prefix.
ip -n "$router" route del 192.168.31.0/24
ctl mat_reconcile
test "$(ctl mat_plan)" = 'apclii0 192.168.32.0/24 192.168.0.0/24'
ip -n "$router" route add 192.168.31.128/25 via 192.168.6.22 dev ztmat0
ctl mat_reconcile
ctl mat_plan | grep -Fx 'apclii0 192.168.32.0/24 192.168.31.128/25'
ip -n "$router" route del 192.168.31.128/25
ip -n "$router" route add 192.168.31.0/24 via 192.168.6.22 dev ztmat0
ctl mat_reconcile
diff -u "$tmp/expected" "$tmp/run/mat.plan"
# Removing route rows clears the dedicated chain; no stale redirect or NAT.
printf 'br0 192.168.32.0/24 ztmat0 192.168.31.0/24 nat\n' > "$tmp/conf/routes.conf"
ctl mat_reconcile
test ! -f "$tmp/run/mat.owned"
if eb -L YNET_ZT_MAT >/dev/null 2>&1; then exit 1; fi
eb -L PREROUTING | grep -E -- '-p (ARP|0x0806).* -j ACCEPT'
broadcast 192.168.31.125 19011
expect 19011 0
printf 'br0 192.168.32.0/24 ztmat0 192.168.31.0/24 route\n' > "$tmp/conf/routes.conf"
ctl mat_reconcile
test -f "$tmp/run/mat.owned"
printf 'client\n' > "$tmp/conf/profile.conf"
ctl mat_reconcile
test ! -f "$tmp/run/mat.owned"
test -z "$(ctl mat_plan)"
ip netns exec "$lan" ping -c 1 -W 2 192.168.32.151 >/dev/null
ctl clear_rules

# Topology matrix: role labels alone must never activate bridge correction.
# Ordinary main-router LAN, wired AP and WISP WAN all have no AP-client
# interface in the LAN bridge. Verify normal forwarding still works.
printf '%s\n' \
    'br0 192.168.32.0/24 ztmat0 192.168.31.0/24 route' \
    'br0 192.168.32.0/24 ztmat0 192.168.0.0/24 route' > "$tmp/conf/routes.conf"
ip -n "$router" link set apclii0 nomaster
ip -n "$wired" addr add 192.168.32.2/24 dev matlan1
ip -n "$wired" route add 192.168.31.0/24 via 192.168.32.151
ip -n "$wired" route add 192.168.0.0/24 via 192.168.32.151
for role in router side bridge wisp auto; do
    printf '%s\n' "$role" > "$tmp/conf/profile.conf"
    test -z "$(ctl mat_plan)"
    ctl install_rules
    test ! -f "$tmp/run/mat.owned"
    if eb -L YNET_ZT_MAT >/dev/null 2>&1; then exit 1; fi
    ip netns exec "$wired" ping -c 1 -W 2 192.168.31.125 >/dev/null
    ip netns exec "$wired" ping -c 1 -W 2 192.168.0.106 >/dev/null
    ctl clear_rules
done
echo 'PASS main router, wired AP/side router and unbridged WISP WAN: no MAT chain, ordinary LAN-to-ZT forwarding'

# A WDS-only bridge port must not be mistaken for AP Client.
ip -n "$router" link set apclii0 down
ip -n "$router" link set apclii0 name wdsi0
ip -n "$router" link set wdsi0 master br0
ip -n "$router" link set wdsi0 up
printf 'bridge\n' > "$tmp/conf/profile.conf"
test -z "$(ctl mat_plan)"
ctl mat_reconcile
test ! -f "$tmp/run/mat.owned"
ip -n "$router" link set wdsi0 nomaster
ip -n "$router" link set wdsi0 down
ip -n "$router" link set wdsi0 name apcli0
ip -n "$router" link set apcli0 master br0
ip -n "$router" link set apcli0 up
# The 2.4 GHz AP-client name is also recognized. Even a router or WISP
# profile may have a second radio bridged to LAN; scope by ingress port.
ip -n "$router" link add apclii0 type veth peer name matsecond0
ip -n "$router" link set apclii0 up
for role in router side bridge wisp auto; do
    printf '%s\n' "$role" > "$tmp/conf/profile.conf"
    ctl mat_plan > "$tmp/actual"
    sed 's/^apclii0 /apcli0 /' "$tmp/expected" > "$tmp/expected2g"
    diff -u "$tmp/expected2g" "$tmp/actual"
    ctl mat_reconcile
    test -f "$tmp/run/mat.owned"
    ctl mat_intact
done
ctl install_rules
broadcast 192.168.31.125 0
broadcast 192.168.0.106 0
ip -n "$router" link set apclii0 master br0
ctl mat_reconcile
test "$(ctl mat_plan | wc -l)" -eq 4
ctl mat_intact
# Changing wireless mode removes the corresponding port and its rules.
ip -n "$router" link set apcli0 nomaster
ctl mat_reconcile
diff -u "$tmp/expected" "$tmp/run/mat.plan"
ip -n "$router" link set apclii0 nomaster
ctl mat_reconcile
test ! -f "$tmp/run/mat.owned"
if eb -L YNET_ZT_MAT >/dev/null 2>&1; then exit 1; fi
ctl clear_rules
echo 'PASS WDS exclusion, 2.4/5 GHz AP-client names, mixed router/WISP roles and bridge membership changes'
echo 'PASS AP-client MAT broadcast failure reproduced; two routed subnets, preserved source, unicast, wired isolation, directed broadcast, source ACL, ICMP round trips, partial failure rollback, IP firewall, route withdrawal, rebuild and cleanup'
