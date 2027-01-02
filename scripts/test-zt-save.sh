#!/bin/sh
# Host-only validation and transaction regression. No live flash or firewall.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
sed '/^case "${1:-}" in/,$d' trunk/user/zerotier/ynet-overlay | sed "s@/tmp/ynet-firewall.lock@$tmp/firewall.lock@g;s@/usr/bin/ynet-netcheck@$tmp/netcheck@g" > "$tmp/overlay"
gcc -Wall -Wextra -Werror trunk/user/zerotier/ynet-netcheck.c -o "$tmp/netcheck"
(
    . "$tmp/overlay"
    conf="$tmp/conf"; run="$tmp/run"; home="$run/zt"
    mkdir -p "$conf" "$home"
    stage="$tmp/stage"; mkdir "$stage"
    iptables() { printf 'v4 %s\n' "$*" >> "$tmp/rules"; }
    ip6tables() { printf 'v6 %s\n' "$*" >> "$tmp/rules"; }
    log() { printf '%s\n' "$*" >> "$tmp/log"; }
    reject() { if "$@"; then echo "Unexpected accept: $*" >&2; exit 1; fi; }
    # Exact failed user submission plus source omission, IPv6 and restrictions.
    custom_rule 'iptables -A INPUT -i zt4qre77tk -s 0.0.0.0/0 -j ACCEPT' check
    custom_rule 'iptables -A INPUT -i zt4qre77tk -j ACCEPT' check
    custom_rule 'ip6tables -A INPUT -i zt+ -s ::/0 -j ACCEPT' check
    custom_rule 'ip6tables -A INPUT -i zt+ -s fe80::/64 -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i br0 -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i eth0 -s 0.0.0.0/0 -j ACCEPT' check
    reject custom_rule 'iptables -A FORWARD -i zt+ -o br0 -s 0.0.0.0/0 -d 192.168.32.0/24 -j ACCEPT' check
    reject custom_rule 'ip6tables -A FORWARD -i zt+ -o br0 -s 0:0:0:0:0:0:0:0/0 -d fd12::/64 -j ACCEPT' check
    reject custom_rule 'iptables -t nat -A POSTROUTING -o br0 -s 0.0.0.0/0 -d 192.168.32.0/24 -j MASQUERADE' check
    custom_rule 'iptables -A INPUT -i zt+ -p tcp --dport 22:443 -m state --state NEW,ESTABLISHED -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i zt+ -p tcp --dport 65536 -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i zt+ -p tcp --dport 443:22 -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i zt+ --dport 22 -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i zt+ -p tcp --dport 22 --dport 80 -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i zt+ -m state --state BOGUS -j ACCEPT' check
    reject custom_rule 'iptables -A INPUT -i zt+ --ctstate NEW -j ACCEPT' check
    reject cidr 0.0.0.0/0
    reject "$tmp/netcheck" prefix6 ::/0
    reject "$tmp/netcheck" firewall6 '::1/0'
    printf '%s\n' 'iptables -A INPUT -i zt+ -j ACCEPT' 'ip6tables -A INPUT -i zt+ -j ACCEPT' > "$stage/custom-firewall.conf"
    custom_rules "$stage/custom-firewall.conf" install4
    custom_rules "$stage/custom-firewall.conf" install6
    custom_rules "$stage/custom-firewall.conf" rpf
    grep -Fx 'v4 -A YNET_ZT_IN -i zt+ -j ACCEPT' "$tmp/rules"
    grep -Fx 'v6 -A YNET_ZT6_IN -i zt+ -j ACCEPT' "$tmp/rules"
    printf '%s\n' '# first' 'iptables -A INPUT -i br0 -j ACCEPT' > "$stage/custom-firewall.conf"
    rc=0; check "$stage" || rc=$?
    test "$rc" = 10
    grep -F 'custom firewall line 2' "$tmp/log"
    rm "$stage/custom-firewall.conf"
    printf '%s\n' 'br0 192.168.32.0/24 zt4qre77tk 192.168.6.0/24 nat' > "$stage/routes.conf"
    check "$stage"
    parse_routes "$stage/routes.conf" install
    grep -F -- '-i zt4qre77tk -o br0 -s 192.168.6.0/24 -d 192.168.32.0/24 -j ACCEPT' "$tmp/rules"
    grep -F -- '-i br0 -o zt4qre77tk -s 192.168.32.0/24 -d 192.168.6.0/24 -m state --state ESTABLISHED,RELATED -j ACCEPT' "$tmp/rules"
    grep -F -- '-o br0 -s 192.168.6.0/24 -d 192.168.32.0/24 -m mark --mark 0x40000000/0x40000000 -j MASQUERADE' "$tmp/rules"
    printf '%s\n' 'ztabc 192.168.6.0/24 ztdef 192.168.7.0/24 nat' > "$stage/routes.conf"
    rc=0; check "$stage" || rc=$?
    test "$rc" = 11
    printf '%s\n' 'br0 192.168.32.0/24 zt4qre77tk 192.168.6.0/24 route' 'zt4qre77tk 192.168.6.0/25 br0 192.168.32.0/24 nat' > "$stage/routes.conf"
    rc=0; check "$stage" || rc=$?
    test "$rc" = 11
    grep -F 'overlapping NAT and non-NAT rules' "$tmp/log"
    printf '%s\n' 'br0 192.168.32.0/24 zt4qre77tk 192.168.0.0/24 route' 'br0 192.168.32.0/24 zt4qre77tk 192.168.6.0/24 nat' > "$stage/routes.conf"
    check "$stage"
    echo 'PASS NAT direction normalization, conflicting NAT rows, custom INPUT IPv4/IPv6 and restricted FORWARD/NAT, detailed validation'
    # Model active daemon and live transaction: only rule files change.
    touch "$run/zt.active" "$run/zt.ready" "$conf/zt.enabled" "$stage/zt.enabled"
    printf 'ade03549c27ab7a8\n' > "$conf/networks.conf"
    cp "$conf/networks.conf" "$stage/networks.conf"
    alive() { return 0; }
    can_reload_zt_rules "$stage" keep
    reject can_reload_zt_rules "$stage" official
    touch "$stage/mdns4.enabled"; reject can_reload_zt_rules "$stage" keep; rm "$stage/mdns4.enabled"
    printf 'different\n' > "$stage/networks.conf"; reject can_reload_zt_rules "$stage" keep
    cp "$conf/networks.conf" "$stage/networks.conf"
    printf 'old\n' > "$conf/routes.conf"
    printf 'new\n' > "$stage/routes.conf"
    backup="$tmp/backup"; mkdir "$backup"; cp "$conf/routes.conf" "$backup/"
    firewall_locked() {
        printf 'firewall %s\n' "$(cat "$conf/routes.conf")" >> "$tmp/events"
        if [ -f "$tmp/fail-rule" ] && [ "$(cat "$conf/routes.conf")" = new ]; then return 1; fi
        return 0
    }
    save_overlay_storage() {
        printf 'save %s\n' "$(cat "$conf/routes.conf")" >> "$tmp/events"
        if [ -f "$tmp/fail-save" ] && [ "$(cat "$conf/routes.conf")" = new ]; then return 1; fi
        return 0
    }
    # Fail if the hot path ever stops the service.
    stop_zt() { echo 'Unexpected stop' >&2; exit 1; }
    quiesce_zt() { echo 'Unexpected quiesce' >&2; exit 1; }
    touch "$tmp/fail-rule"
    rc=0; reload_zt_config "$stage" "$backup" routes.conf || rc=$?
    test "$rc" = 1; grep -qx old "$conf/routes.conf"; test ! -e "$backup"
    rm "$tmp/fail-rule"; mkdir "$backup"; cp "$conf/routes.conf" "$backup/"
    touch "$tmp/fail-save"
    rc=0; reload_zt_config "$stage" "$backup" routes.conf || rc=$?
    test "$rc" = 1; grep -qx old "$conf/routes.conf"; grep -qx 'save old' "$tmp/events"
    rm "$tmp/fail-save"; mkdir "$backup"; cp "$conf/routes.conf" "$backup/"
    reload_zt_config "$stage" "$backup" routes.conf
    grep -qx new "$conf/routes.conf"; test ! -e "$backup"
    echo 'PASS live save, firewall failure rollback, flash failure rollback, restart criteria'
)
# Test the actual frontend mode normalization using its source, not a duplicate.
node - <<'JS'
const fs=require('fs'), assert=require('assert'), vm=require('vm');
const page=fs.readFileSync('trunk/user/www/n56u_ribbon_fixed/Advanced_ZeroTier_Content.asp','utf8');
const fn=page.slice(page.indexOf('function normalizeNat('),page.indexOf('function addRoute('));
const ctx={};vm.createContext(ctx);vm.runInContext(fn,ctx);
const row=(a,b,mode)=>({fields:[{value:a},{value:'192.168.32.0/24'},{value:b},{value:'192.168.6.0/24'}],select:{value:mode},getElementsByTagName(k){return k==='input'?this.fields:[this.select];}});
let r=row('br0','zt4qre77tk','route');assert(ctx.normalizeNat(r));assert.equal(r.fields[0].value,'br0');
r.select.value='nat';assert(ctx.normalizeNat(r));assert.deepStrictEqual(r.fields.map(f=>f.value),['zt4qre77tk','192.168.6.0/24','br0','192.168.32.0/24']);
assert(ctx.normalizeNat(r));r.select.value='route';assert(ctx.normalizeNat(r));assert.equal(r.fields[0].value,'zt4qre77tk');
assert(!ctx.normalizeNat(row('ztabc','ztdef','nat')));
assert(page.includes('showLoading();')&&page.includes('hideLoading();')&&page.includes('proceeding_bar')&&page.includes('position:fixed!important'));
const root='trunk/user/www/n56u_ribbon_fixed/';
for(const path of ['jquery.js','state.js','general.js','popup.js','bootstrap/css/bootstrap.min.css','bootstrap/css/main.css','bootstrap/img/loading_bg.png']) assert(fs.existsSync(root+path),path);
const state=fs.readFileSync(root+'state.js','utf8');assert(state.includes('function show_loading_obj()')&&state.includes('id="proceeding_bar"'));
const frp=fs.readFileSync(root+'Advanced_FRP_Content.asp','utf8');
assert(frp.includes('src="/bootstrap/js/bootstrap.min.js"')&&frp.includes('showLoading();')&&frp.includes('frp-applying'));
for(const m of frp.matchAll(/<script>([\s\S]*?)<\/script>/g)) new vm.Script(m[1].replace(/<%[\s\S]*?%>/g,''));
console.log('PASS actual frontend route mode normalization and native loading resource references (ZT and FRP)');
JS
