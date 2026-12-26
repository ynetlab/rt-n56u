#!/bin/sh
# Unprivileged host tests; no real netfilter, sysctls, flash writes or router.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
sed '/^case "\${1:-}" in/,$d' trunk/user/zerotier/ynet-overlay > "$tmp/overlay"
(
    . "$tmp/overlay"
    conf="$tmp/conf"; run="$tmp/run"; mkdir "$conf" "$run"
    rules="$tmp/rules"
    iptables() { printf 'ipv4 %s\n' "$*" >> "$rules"; }
    ip6tables() { printf 'ipv6 %s\n' "$*" >> "$rules"; }
    http_port=8080; https_port=8443
    nvram() {
        case "$2" in
            ynet_http_port) printf '%s\n' "$http_port";;
            ynet_https_port) printf '%s\n' "$https_port";;
            *) printf '\n';;
        esac
    }
    needs_forwarding() { return 1; }
    relax_iface() { printf 'rpf %s\n' "$*" >> "$rules"; }
    needs_forwarding6() { return 1; }
    restore_forwarding() { :; }
    restore6() { :; }
    printf 'client\n' > "$conf/profile.conf"
    : > "$rules"
    install_rules
    grep -Fx 'ipv4 -A YNET_ZT_IN -i zt+ -p tcp --dport 8080 -j ACCEPT' "$rules"
    grep -Fx 'ipv4 -A YNET_ZT_IN -i zt+ -p tcp --dport 8443 -j ACCEPT' "$rules"
    grep -Fx 'ipv4 -I INPUT 1 -j YNET_ZT_IN' "$rules"
    grep -Fx 'ipv4 -t mangle -A YNET_ZT_MARK -i zt+ -p tcp --dport 8080' "$rules"
    grep -Fx 'ipv4 -A YNET_ZT_IN -i zt+ -p icmp --icmp-type echo-request -m limit --limit 5/sec --limit-burst 10 -j ACCEPT' "$rules"
    grep -Fx 'rpf zt+' "$rules"
    grep -Fx 'ipv4 -A YNET_ZT_FWD -i zt+ -j DROP' "$rules"
    grep -Fx 'ipv4 -A YNET_ZT_FWD -o zt+ -j DROP' "$rules"
    allow=$(grep -n 'ipv4 -A YNET_ZT_IN .*--dport 8080' "$rules" | cut -d: -f1)
    deny=$(grep -nFx 'ipv4 -A YNET_ZT_IN -i zt+ -j DROP' "$rules" | cut -d: -f1)
    test "$allow" -lt "$deny"
    if grep -Eq 'YNET_ZT_FWD.*--dport (8080|8443)|--dport (22|23|80|443) ' "$rules"; then exit 1; fi
    : > "$rules"; install6
    grep -Fx 'ipv6 -A YNET_ZT6_IN -i zt+ -p tcp --dport 8443 -j ACCEPT' "$rules"
    allow=$(grep -n 'ipv6 -A YNET_ZT6_IN .*--dport 8443' "$rules" | cut -d: -f1)
    deny=$(grep -nFx 'ipv6 -A YNET_ZT6_IN -i zt+ -j DROP' "$rules" | cut -d: -f1)
    test "$allow" -lt "$deny"
    printf '0' > "$conf/web-access.conf"
    : > "$rules"; install_rules; install6
    if grep -Eq -- '--dport|echo-request|--icmpv6-type 128|^rpf ' "$rules"; then exit 1; fi
    grep -Fx 'ipv4 -A YNET_ZT_IN -i zt+ -j DROP' "$rules"
    grep -Fx 'ipv6 -A YNET_ZT6_IN -i zt+ -j DROP' "$rules"
    printf '1' > "$conf/web-access.conf"
    http_port=0; https_port=65536
    : > "$rules"; install_web_access iptables YNET_ZT_IN; test ! -s "$rules"
    http_port=18080; https_port=0
    install_web_access iptables YNET_ZT_IN
    test "$(wc -l < "$rules")" -eq 2
    grep -Fx 'ipv4 -t mangle -A YNET_ZT_MARK -i zt+ -p tcp --dport 18080' "$rules"
    grep -Fx 'ipv4 -A YNET_ZT_IN -i zt+ -p tcp --dport 18080 -j ACCEPT' "$rules"
    printf 'invalid' > "$conf/web-access.conf"
    : > "$rules"; install_web_access iptables YNET_ZT_IN; test ! -s "$rules"
    if check "$conf"; then echo 'Invalid web access config accepted' >&2; exit 1; fi
    printf '1' > "$conf/web-access.conf"
    printf 'auto\n' > "$conf/profile.conf"
    printf '%s\n' 'iptables -A INPUT -i zt+ -s 192.168.6.4/32 -p tcp --dport 18080 -j DROP' > "$conf/custom-firewall.conf"
    : > "$rules"; install_rules
    custom=$(grep -n 'ipv4 -A YNET_ZT_IN .*192.168.6.4/32.*-j DROP' "$rules" | cut -d: -f1)
    builtin=$(grep -n 'ipv4 -A YNET_ZT_IN .*--dport 18080.*-j ACCEPT' "$rules" | cut -d: -f1)
    test "$custom" -lt "$builtin"
    echo 'PASS ZT-only web access, client mode, custom precedence, IPv4/IPv6, disabled and dynamic ports'
)
python3 - "$tmp" <<'PY'
import pathlib, re, sys
p=pathlib.Path(sys.argv[1])
src=pathlib.Path('trunk/user/httpd/httpd.c').read_text()
types=src[src.index('/* A multi-family in_addr. */'):src.index('typedef struct conn_item')]
fn=src[src.index('static int\nis_safe_ifname('):src.index('\nvoid\nfill_login_ip(')]
fn=fn.replace('/etc/storage/ynet-overlay/',str(p)+'/').replace('/tmp/ynet-overlay/',str(p)+'/')
h=r'''
#define _GNU_SOURCE
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <ifaddrs.h>
#define IFNAME_BR "br0"
'''
stubs=r'''
static struct ifaddrs iface;
static usockaddr local_addr, if_addr, if_mask;
static int fake_getifaddrs(struct ifaddrs **out) { *out=&iface; return 0; }
static void fake_freeifaddrs(struct ifaddrs *out) { (void)out; }
static int fake_getsockname(int fd, struct sockaddr *out, socklen_t *len) {
    (void)fd; assert(*len>=sizeof(local_addr));
    memcpy(out,&local_addr,sizeof(local_addr)); *len=sizeof(local_addr); return 0;
}
#define getifaddrs fake_getifaddrs
#define freeifaddrs fake_freeifaddrs
#define getsockname fake_getsockname
'''
main=r'''
static void touch(const char *path, const char *value) {
    FILE *f=fopen(path,"w"); assert(f); fputs(value,f); assert(fclose(f)==0);
}
static void setup4(const char *name, const char *ip, const char *dst) {
    memset(&iface,0,sizeof(iface));
    memset(&if_addr,0,sizeof(if_addr));
    memset(&if_mask,0,sizeof(if_mask));
    memset(&local_addr,0,sizeof(local_addr));
    iface.ifa_name=(char*)name;
    iface.ifa_flags=IFF_UP;
    iface.ifa_addr=&if_addr.sa; iface.ifa_netmask=&if_mask.sa;
    if_addr.sa.sa_family=if_mask.sa.sa_family=local_addr.sa.sa_family=AF_INET;
    assert(inet_pton(AF_INET,ip,&if_addr.sa_in.sin_addr)==1);
    assert(inet_pton(AF_INET,dst,&local_addr.sa_in.sin_addr)==1);
    assert(inet_pton(AF_INET,"255.255.255.0",&if_mask.sa_in.sin_addr)==1);
}
int main(void) {
    uaddr peer={0}; peer.family=AF_INET;
    peer.len=sizeof(peer.addr.in4);
    assert(inet_pton(AF_INET,"192.168.6.2",&peer.addr.in4)==1);
    unlink("ACTIVE"); unlink("ENABLED"); unlink("ACCESS");
    setup4("ztabc123456","192.168.6.22","192.168.6.22");
    assert(!is_safe_ipaddr(&peer,5));
    touch("ENABLED",""); touch("ACTIVE","");
    assert(is_safe_ipaddr(&peer,5));
    setup4("ztabc123456","192.168.6.22","192.168.31.1");
    assert(!is_safe_ipaddr(&peer,5));
    setup4("eth0","192.168.6.22","192.168.6.22");
    assert(!is_safe_ipaddr(&peer,5));
    setup4("ztabc123456","192.168.6.22","192.168.6.22");
    assert(inet_pton(AF_INET,"192.168.7.2",&peer.addr.in4)==1);
    assert(!is_safe_ipaddr(&peer,5));
    assert(inet_pton(AF_INET,"192.168.6.2",&peer.addr.in4)==1);
    touch("ACCESS","0");
    assert(!is_safe_ipaddr(&peer,5));
    setup4("br0","192.168.6.22","192.168.6.22");
    assert(is_safe_ipaddr(&peer,5));
    setup4("ztabc123456","192.168.6.22","192.168.6.22");
    touch("ACCESS","1");
    assert(is_safe_ipaddr(&peer,5));
#if defined(USE_IPV6)
    peer.family=AF_INET6; peer.len=sizeof(peer.addr.in6);
    assert(inet_pton(AF_INET6,"::ffff:192.168.6.2",&peer.addr.in6)==1);
    local_addr.sa.sa_family=AF_INET6;
    assert(inet_pton(AF_INET6,"::ffff:192.168.6.22",&local_addr.sa_in6.sin6_addr)==1);
    assert(is_safe_ipaddr(&peer,5));
    memset(&if_addr,0,sizeof(if_addr));
    memset(&if_mask,0,sizeof(if_mask));
    memset(&local_addr,0,sizeof(local_addr));
    if_addr.sa.sa_family=if_mask.sa.sa_family=local_addr.sa.sa_family=AF_INET6;
    assert(inet_pton(AF_INET6,"fd12:3456::22",&if_addr.sa_in6.sin6_addr)==1);
    assert(inet_pton(AF_INET6,"fd12:3456::22",&local_addr.sa_in6.sin6_addr)==1);
    assert(inet_pton(AF_INET6,"ffff:ffff:ffff:ffff::",&if_mask.sa_in6.sin6_addr)==1);
    assert(inet_pton(AF_INET6,"fd12:3456::2",&peer.addr.in6)==1);
    assert(is_safe_ipaddr(&peer,5));
    assert(inet_pton(AF_INET6,"fd12:3457::2",&peer.addr.in6)==1);
    assert(!is_safe_ipaddr(&peer,5));
#endif
    unlink("ACTIVE"); unlink("ENABLED"); unlink("ACCESS");
    return 0;
}
'''
main=main.replace('"ACTIVE"','"'+str(p/'zt.active')+'"').replace('"ENABLED"','"'+str(p/'zt.enabled')+'"').replace('"ACCESS"','"'+str(p/'web-access.conf')+'"')
(p/'web.c').write_text(h+types+stubs+fn+main)
page=pathlib.Path('trunk/user/www/n56u_ribbon_fixed/Advanced_ZeroTier_Content.asp').read_text()
web=pathlib.Path('trunk/user/httpd/web_ex.c').read_text()
service=pathlib.Path('trunk/user/rc/services.c').read_text()
overlay=pathlib.Path('trunk/user/zerotier/ynet-overlay').read_text()
assert 'web-access.conf zt.enabled' in overlay
assert 'ynet_field(dir,"web-access.conf","web_access",1)' in web
assert 'web-access.conf","mdns4.enabled' in web
assert 'nvram_set_int_temp("ynet_http_port", http_port)' in service
assert 'nvram_set_int_temp("ynet_https_port", ynet_https_port)' in service
assert 'notify-firewall' in service and 'nvram get ynet_http_port' in overlay
assert 'dataType:"json"' in page and 'url:"/ynet_overlay.cgi"' in page
assert 'showLoading();' in page and 'hideLoading();' in page
assert 'location.href' not in page and 'location.reload' not in page and 'confirm(' not in page and 'alert(' not in page
assert 'name="web_access"' in page and 'ynet_overlay("csrf")' in page
assert 'url:"/ynet_zt_status.cgi"' in page
assert 'ynet_zt_status.cgi' in web and 'ynet_zt_status.cgi' in src
assert 'table-layout:fixed' in page
assert 'result_code' in web and 'if(!get_login_safe()||!ynet_available()||!ynet_token())' in web
scripts=re.findall(r'<script>(.*?)</script>',page,re.S)
assert len(scripts)==1
(p/'zt.js').write_text(re.sub(r'<%.*?%>','',scripts[0],flags=re.S))
PY
gcc -Wall -Wextra -Werror "$tmp/web.c" -o "$tmp/web4"
"$tmp/web4"
gcc -Wall -Wextra -Werror -DUSE_IPV6 "$tmp/web.c" -o "$tmp/web6"
"$tmp/web6"
node --check "$tmp/zt.js"
echo 'PASS native HTTP trust classification (IPv4, IPv6 and mapped IPv4), same-page apply wiring and JavaScript syntax'
