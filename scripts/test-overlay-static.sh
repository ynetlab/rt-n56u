#!/bin/sh
# Host-only regression checks; no router, flash, network changes or firmware build.
set -eu
cd "$(dirname "$0")/.."
bash -n scripts/build-overlay.sh
bash -n scripts/ci-padavan.sh
bash -n trunk/build_firmware_modify
dash -n trunk/user/zerotier/ynet-overlay
dash -n trunk/user/scripts/mtd_storage.sh
for f in trunk/user/zerotier/*.c; do
    gcc -std=gnu99 -Wall -Wextra -fsyntax-only "$f"
done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
# Extract definitions only; do not execute service dispatch or touch real firewall.
sed '/^case "${1:-}" in/,$d' trunk/user/zerotier/ynet-overlay > "$tmp/functions"
. "$tmp/functions"
conf="$tmp/conf";run="$tmp/run";mkdir "$conf" "$run"
assert_reject() { if "$@"; then echo "Unexpected accept: $*" >&2; exit 1; fi; }
iface br0
iface ztabc123456
assert_reject iface br0abc
assert_reject iface zt
cidr 192.168.6.0/24
cidr 192.168.31.1/32
assert_reject cidr 192.168.31.1/24
assert_reject cidr 192.168.31.0/33
assert_reject cidr 192.168.031.0/24
nonoverlap 192.168.6.0/24 192.168.31.0/24
assert_reject nonoverlap 192.168.6.0/24 192.168.6.128/25
iptables() { printf '%s\n' "$*" >> "$tmp/rules"; }
printf '%s\n' 'ztabc123456 192.168.6.0/24 br0 192.168.31.0/24 nat' > "$conf/routes.conf"
parse_routes "$conf/routes.conf" check
parse_routes "$conf/routes.conf" install
grep -F -- '-i br0 -o ztabc123456 -s 192.168.31.0/24 -d 192.168.6.0/24 -m state --state ESTABLISHED,RELATED -j ACCEPT' "$tmp/rules"
printf '%s\n' 'iptables -t nat -I POSTROUTING 1 -s 192.168.6.0/24 -d 192.168.31.0/24 -o br0 -j SNAT --to-source 192.168.31.1' > "$conf/custom-firewall.conf"
custom_rules "$conf/custom-firewall.conf" check
printf '%s\n' 'iptables -A FORWARD -i br0 -o br1 -s 192.168.6.0/24 -d 192.168.31.0/24 -j ACCEPT' > "$conf/custom-firewall.conf"
assert_reject custom_rules "$conf/custom-firewall.conf" check
touch "$conf/zt.enabled" "$run/zt.active"
watch_enabled zt
rm "$run/zt.active"
assert_reject watch_enabled zt
# Verify no global hardware NAT disable/reload was reintroduced.
if grep -Eq 'rmmod hw_nat|software_path' trunk/user/zerotier/ynet-overlay; then exit 1; fi
echo "Host source regression checks passed"
