#!/bin/sh
# Real Linux netfilter test in isolated namespaces (root on CI only).
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
router=ynet-r-$$
peer=ynet-p-$$
lan=ynet-l-$$
cleanup() {
    for ns in "$router" "$peer" "$lan"; do
        ip netns pids "$ns" 2>/dev/null | xargs -r kill 2>/dev/null || :
        ip netns del "$ns" 2>/dev/null || :
    done
    rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
for ns in "$router" "$peer" "$lan"; do
    ip netns add "$ns"
    ip -n "$ns" link set lo up
done
ip link add ztci123456 type veth peer name ztpeer123456
ip link set ztci123456 netns "$router"
ip link set ztpeer123456 netns "$peer"
ip link add br0 type veth peer name ynetcli1234
ip link set br0 netns "$router"
ip link set ynetcli1234 netns "$lan"
ip -n "$router" addr add 192.168.6.31/24 dev ztci123456
ip -n "$peer" addr add 192.168.6.2/24 dev ztpeer123456
ip -n "$router" addr add 192.168.32.151/24 dev br0
ip -n "$lan" addr add 192.168.32.2/24 dev ynetcli1234
ip -n "$router" link set ztci123456 up
ip -n "$peer" link set ztpeer123456 up
ip -n "$router" link set br0 up
ip -n "$lan" link set ynetcli1234 up
sed '/^case "\${1:-}" in/,$d' trunk/user/zerotier/ynet-overlay > "$tmp/overlay"
mkdir "$tmp/conf" "$tmp/run"
printf 'client\n' > "$tmp/conf/profile.conf"
cat > "$tmp/install" <<'SH'
set -eu
. "$1/overlay"
conf="$1/conf"; run="$1/run"
nvram() {
    case "$2" in
        ynet_http_port) echo 18080;;
        ynet_https_port) echo 0;;
        *) echo 3;;
    esac
}
# Exercise actual install_rules / iptables; no host sysctl modifications.
restore_forwarding() { :; }
restore6() { :; }
relax_iface() { :; }
clear_rules
install_rules
SH
ip netns exec "$router" sh "$tmp/install" "$tmp"
ip netns exec "$router" python3 -m http.server 18080 --bind 0.0.0.0 > "$tmp/web.log" 2>&1 &
ip netns exec "$router" python3 -m http.server 18081 --bind 0.0.0.0 > "$tmp/other.log" 2>&1 &
get() { ip netns exec "$1" curl --noproxy '*' -fsS --connect-timeout 2 --max-time 3 "$2" >/dev/null 2>&1; }
for i in 1 2 3 4 5; do
    if get "$lan" http://192.168.32.151:18080 && get "$lan" http://192.168.32.151:18081; then break; fi
    sleep 1
done
get "$lan" http://192.168.32.151:18081
get "$peer" http://192.168.6.31:18080
get "$peer" http://192.168.6.31:18081
ip netns exec "$peer" ping -c 1 -W 2 192.168.6.31 >/dev/null
# Simulate an AP path where incoming packets are UNTRACKED.
ip netns exec "$router" iptables -t raw -A PREROUTING -i ztci123456 -p tcp --dport 18080 -j NOTRACK
ip netns exec "$router" iptables -t raw -A OUTPUT -o ztci123456 -p tcp --sport 18080 -j NOTRACK
get "$peer" http://192.168.6.31:18080
ip netns exec "$router" iptables -t mangle -L YNET_ZT_MARK -n -v -x
ip netns exec "$router" iptables -L YNET_ZT_IN -n -v -x
# Turning management off closes new Web and Ping but leaves LAN access intact.
printf '0' > "$tmp/conf/web-access.conf"
ip netns exec "$router" sh "$tmp/install" "$tmp"
if get "$peer" http://192.168.6.31:18080 || get "$peer" http://192.168.6.31:18081; then echo 'Disabled service still reachable'; exit 1; fi
if ip netns exec "$peer" ping -c 1 -W 1 192.168.6.31 >/dev/null 2>&1; then echo 'Disabled Ping still reachable'; exit 1; fi
get "$lan" http://192.168.32.151:18080
echo 'PASS real netfilter: ZT all local services, untracked HTTP, Ping, disable, LAN unaffected'

# Real forwarding transitions: same UI row br0 -> ZT, only change mode.
printf 'bridge\n' > "$tmp/conf/profile.conf"
printf '1\n' > "$tmp/conf/web-access.conf"
ip -n "$peer" route add 192.168.32.0/24 via 192.168.6.31
ip -n "$lan" route add 192.168.6.0/24 via 192.168.32.151
ip netns exec "$lan" python3 -u -m http.server 18082 --bind 192.168.32.2 > "$tmp/lan.log" 2>&1 &
ip netns exec "$peer" python3 -u -m http.server 18083 --bind 192.168.6.2 > "$tmp/peer.log" 2>&1 &
printf '%s\n' 'br0 192.168.32.0/24 ztci123456 192.168.6.0/24 route' > "$tmp/conf/?routes.conf"
ip netns exec "$router" sh "$tmp/install" "$tmp"
sleep 1
get "$peer" http://192.168.32.2:18082/?route
get "$lan" http://192.168.6.2:18083/?route
grep -F '192.168.6.2 - -' "$tmp/lan.log"
grep -F '192.168.32.2 - -' "$tmp/peer.log"
# Test the user-visible direction (LAN first); backend must normalize.
printf '%s\n' 'br0 192.168.32.0/24 ztci123456 192.168.6.0/24 nat' > "$tmp/conf/?routes.conf"
ip netns exec "$router" sh "$tmp/install" "$tmp"
ip -n "$lan" route del 192.168.6.0/24
get "$peer" http://192.168.32.2:18082/?nat
grep -F '192.168.32.151 - -' "$tmp/lan.log"
ip -n "$lan" route add 192.168.6.0/24 via 192.168.32.151
if get "$lan" http://192.168.6.2:18083/?nat; then echo 'NAT allowed unsolicited reverse flow'; exit 1; fi
# Switch back, ensure no scoped NAT rule remains and original source returns.
printf '%s\n' 'br0 192.168.32.0/24 ztci123456 192.168.6.0/24 route' > "$tmp/conf/?routes.conf"
ip netns exec "$router" sh "$tmp/install" "$tmp"
get "$peer" http://192.168.32.2:18082/?route2
get "$lan" http://192.168.6.2:18083/?route2
grep -E '192\.168\.6\.2 .*GET /\?route2 ' "$tmp/lan.log"
if ip netns exec "$router" iptables -t nat -S YNET_ZT_NAT | grep -q MASQUERADE; then exit 1; fi
echo 'PASS route -> NAT -> route, real packets, original and translated source IPs, reverse isolation'
