#!/bin/sh
# Execute exact migration state-machine and both versions' default handling
# with a mocked NVRAM API. No real flash or credentials are used.
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
if [ -n "${NORMAL_RC_SOURCE:-}" ]; then
    cp "$NORMAL_RC_SOURCE" "$T/normal.c"
else
    git show 49d4e7ad147294f770f41cda90e7aea421efcc3f:trunk/user/rc/rc.c > "$T/normal.c"
fi
python3 - "$T" <<'PY'
from pathlib import Path
import sys
t=Path(sys.argv[1])
m=Path("trunk/user/rc/rc.c").read_text()
n=(t/"normal.c").read_text()
# Extract the actual functions, not a separately implemented model.
a=m.index('#define MIGRATION_KEY')
b=m.index('static void\nload_wireless_modules',a)
m=m[a:b].replace('"/tmp/ynet-hiboy-migration.', '"'+str(t)+'/ynet-hiboy-migration.')
a=n.index('static int\nnvram_restore_defaults(void)')
b=n.index('static void\nload_wireless_modules',a)
n=n[a:b].replace('nvram_restore_defaults(void)','normal_restore_defaults(void)')
(t/'functions.h').write_text(m+n)
PY
cat > "$T/test.c" <<'C'
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define BOARD_PID "MI-R3G"
#define MTD_PART_NAME_FACTORY "Factory"
struct kv { char k[64],v[256]; };
static struct kv live[128], durable[128];
static int fail_commit,fail_storage,fail_unset,clear_calls,last_stage;
static int nvram_modem_type,nvram_modem_rule,nvram_nf_nat_type,nvram_ipv6_type;
struct nvram_pair {const char *name,*value;};
static struct nvram_pair router_defaults[]={
 {"restore_defaults","0"},{"mtd_rwfs_mount","0"},{"lan_ipaddr","192.168.2.1"},
 {"sw_mode","1"},{"wan_proto","dhcp"},{"wl_ssid","MI-R3G_5G_%s"},
 {"rt_ssid","MI-R3G_%s"},{"wl_radio_x","1"},{"rt_radio_x","1"},
 {"dhcp_enable_x","1"},{"http_passwd","admin"},{NULL,NULL}};
static char *nvram_get(const char *k) {
 for (int i=0;i<128;i++) if (live[i].k[0]&&!strcmp(live[i].k,k)) return live[i].v;
 return NULL;
}
static int nvram_match(const char *k,const char *v){char *p=nvram_get(k);return p&&!strcmp(p,v);}
static int nvram_get_int(const char *k){char *p=nvram_get(k);return p?atoi(p):0;}
static int nvram_set(const char *k,const char *v){
 for(int i=0;i<128;i++) if(!strcmp(live[i].k,k)||!live[i].k[0]){
  strcpy(live[i].k,k);strcpy(live[i].v,v);return 0;
 }return -1;
}
static int nvram_unset(const char *k){
 if(fail_unset&&!strcmp(k,"buildno"))return -1;
 for(int i=0;i<128;i++)if(!strcmp(live[i].k,k)){memset(&live[i],0,sizeof(live[i]));break;}
 return 0;
}
static int nvram_clear(void){clear_calls++;memset(live,0,sizeof live);return 0;}
static int nvram_commit(void){if(fail_commit)return -1;memcpy(durable,live,sizeof live);return 0;}
static int check_if_file_exist(const char *p){return access(p,F_OK)==0;}
static int get_wired_mac_e2p_offset(int n){(void)n;return 0;}
static int flash_mtd_read(const char *p,int off,unsigned char *b,int len){(void)p;(void)off;(void)len;b[0]=0xab;b[1]=0xcd;return 0;}
static int klogctl(int op,char *b,int n){(void)op;(void)b;(void)n;return 0;}
static int get_ipv6_type(void){return 0;}
static int mock_system(const char *cmd){
 if(strstr(cmd,"--migration-first"))last_stage=1;
 else if(strstr(cmd,"--migration-normal"))last_stage=2;
 else abort();
 return fail_storage ? 1 : 0;
}
#define system mock_system
#include "functions.h"
#undef system
static const char *keys[]={"lan_ipaddr","lan_netmask","wan_proto","wan_pppoe_username","wan_pppoe_passwd","wl_ssid","rt_ssid","wl_wpa_psk","rt_wpa_psk","wl_mode_x","rt_mode_x","wl_sta_ssid","wl_sta_wpa_psk","wl_sta_wisp","dhcp_enable_x","dhcp_start","dhcp_end","sr_rulelist","http_username","http_passwd","sw_mode",NULL};
static const char *values[]={"192.168.32.1","255.255.255.0","pppoe","test-user","test-password","test-5g","test-2g","test-key-5g","test-key-2g","4","0","test-uplink","test-uplink-key","0","1","192.168.32.100","192.168.32.200","test-route-list","test-admin","test-admin-pw","1",NULL};
static void fresh(const char *mode,const char *proto,const char *wisp){
 memset(live,0,sizeof live);memset(durable,0,sizeof durable);
 fail_commit=fail_storage=fail_unset=clear_calls=last_stage=0;
 metadata_ok=1;
 for(int i=0;keys[i];i++)assert(nvram_set(keys[i],values[i])==0);
 nvram_set("restore_defaults","0");
 nvram_set("mtd_rwfs_mount","1");
 nvram_set("buildno","");nvram_set("buildinfo","");nvram_set("extendno","");
 nvram_set("sw_mode",mode);nvram_set("wan_proto",proto);nvram_set("wl_sta_wisp",wisp);
 assert(nvram_commit()==0);
}
static void preserved(const char *mode,const char *proto,const char *wisp){
 for(int i=0;keys[i];i++){
  const char *want=values[i];
  if(!strcmp(keys[i],"sw_mode"))want=mode;
  if(!strcmp(keys[i],"wan_proto"))want=proto;
  if(!strcmp(keys[i],"wl_sta_wisp"))want=wisp;
  assert(nvram_match(keys[i],want));
 }
 assert(clear_calls==0);
}
static void boot(void){
 metadata_ok=1;
 migration_prepare();
 int reset=nvram_restore_defaults(migration_pending);
 migration_finalize(reset);
}
static void reboot(void){memcpy(live,durable,sizeof live);boot();}
static void successful(const char *mode,const char *proto,const char *wisp){
 fresh(mode,proto,wisp);boot();
 assert(last_stage==1);assert(!migration_ready());assert(check_if_file_exist(MIGRATION_STAGE1));
 assert(nvram_match("mtd_rwfs_mount","0"));
 assert(!nvram_get("buildno")&&!nvram_get("buildinfo")&&!nvram_get("extendno"));
 preserved(mode,proto,wisp);
 reboot();assert(last_stage==2);assert(migration_ready());
 preserved(mode,proto,wisp);
 assert(normal_restore_defaults()==0);
 preserved(mode,proto,wisp);
}
int main(void){
 successful("1","pppoe","0");successful("1","dhcp","0");successful("3","dhcp","0");successful("1","dhcp","1");
 puts("PASS main router PPPoE/DHCP, AP bridge and WISP fixtures retain network keys through migration, reboot and ordinary defaults");
 fresh("1","pppoe","0");fail_storage=1;boot();assert(!migration_ready());assert(!nvram_get(MIGRATION_KEY));preserved("1","pppoe","0");
 fail_storage=0;reboot();assert(last_stage==1);assert(!migration_ready());reboot();assert(migration_ready());
 fresh("1","pppoe","0");fail_commit=1;boot();assert(!migration_ready());assert(!nvram_get(MIGRATION_KEY));preserved("1","pppoe","0");
 fail_commit=0;reboot();assert(last_stage==1);assert(!migration_ready());reboot();assert(migration_ready());
 fresh("1","pppoe","0");fail_unset=1;boot();assert(!migration_ready());assert(!nvram_get(MIGRATION_KEY));
 fail_unset=0;reboot();assert(last_stage==1);reboot();assert(migration_ready());
 puts("PASS Storage failure, commit failure, metadata removal failure: retry and block second-stage upgrade");
 fresh("1","pppoe","0");nvram_set("restore_defaults","1");nvram_commit();reboot();
 assert(clear_calls==1);assert(nvram_match("lan_ipaddr","192.168.2.1"));assert(!migration_ready());
 puts("PASS intentional factory reset remains supported");
 return 0;
}
C
cc -std=c99 -Wall -Wextra -Werror "$T/test.c" -o "$T/test"
"$T/test"
