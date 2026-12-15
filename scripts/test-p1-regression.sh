#!/bin/sh
# Unprivileged, host-only tests. Never run real iptables or mtd_write.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT HUP INT TERM
sed '/^case "${1:-}" in/,$d' trunk/user/zerotier/ynet-overlay | sed 's@/tmp/ynet-firewall.lock@"$t/firewall.lock"@g; s@>""\$t/firewall.lock""@>"$t/firewall.lock"@g' > "$t/overlay"
sed '/^# Preserve the native HTTP upload\/download filename/,$d' trunk/user/scripts/mtd_storage.sh > "$t/storage"
(
    . "$t/overlay"
    run="$t/run"; conf="$t/conf"; mkdir "$run" "$conf"
    log() { :; }
    sleep() { :; }
    # Real FD contention, with accelerated retry.
    ( exec 6>"$t/lock"; flock -x 6; touch "$t/held"; while [ ! -f "$t/release" ]; do /bin/sleep .05; done ) &
    holder=$!
    while [ ! -f "$t/held" ]; do /bin/sleep .05; done
    exec 8>"$t/lock"
    if lock_wait 8 2; then touch "$t/release"; wait "$holder"; exit 1; fi
    touch "$t/release"; wait "$holder"
    lock_wait 8 1; exec 8>&-
    echo 'PASS bounded lock contention and reacquisition'
    # Isolate runtime functions from real netfilter and sysctls.
    guard_add() { echo guard >> "$t/events"; }
    guard_del() { echo unguard >> "$t/events"; }
    native_guard_del() { echo native-clear >> "$t/events"; }
    owned_chains_gone() { [ ! -f "$t/chain-remains" ]; }
    clear_rules() { echo clear >> "$t/events"; }
    install_rules() { echo install >> "$t/events"; }
    restore6() { :; }
    restore_forwarding() { :; }
    watch_stop() { :; }
    quiesce_zt() { echo quiesce >> "$t/events"; }
    retry_clear() { :; }
    firewall_locked
    test ! -e "$t/events"
    stop_zt
    test "$(cat "$t/events")" = quiesce
    : > "$t/events"
    touch "$run/zt.active" "$conf/zt.enabled"
    firewall_locked
    test -f "$run/zt.owned"
    grep -qx install "$t/events"
    # A partial shutdown must not remove the ownership marker.
    quiesce_zt() { return 1; }
    if stop_zt; then exit 1; fi
    test -f "$run/zt.owned"
    quiesce_zt() { echo quiesce >> "$t/events"; }
    touch "$t/chain-remains"
    if stop_zt; then exit 1; fi
    test -f "$run/zt.owned"
    rm "$t/chain-remains"
    stop_zt
    test ! -e "$run/zt.owned"
    grep -qx native-clear "$t/events"
    echo 'PASS disabled firewall isolation, active ownership, failed and successful stop'
)
(
    . "$t/storage"
    dir_storage="$t/live"; mkdir "$dir_storage" "$t/hash"
    tmp="$t/storage.tar"; tbz="$tmp.bz2"; hsh="$t/hash/md5"; slk="$t/locked"
    mtd_part_dev="$t/flash"; mtd_part_size=524288
    logger() { :; }
    # GNU md5sum uses --status; firmware BusyBox md5sum uses -s.
    md5sum() {
        if [ "$#" = 3 ] && [ "$1" = -c ] && [ "$2" = -s ]; then
            command md5sum -c --status "$3"
        else
            command md5sum "$@"
        fi
    }
    mtd_write() {
        [ "$1" = write ] || return 1
        [ ! -f "$t/fail" ] || return 1
        cp "$2" "$mtd_part_dev"
        echo write >> "$t/writes"
    }
    printf 'native config\n' > "$dir_storage/start_script.sh"
    printf 'hidden\n' > "$dir_storage/.hidden"
    mkdir "$dir_storage/ynet-overlay"
    printf 'identity\n' > "$dir_storage/ynet-overlay/identity"
    ln -s start_script.sh "$dir_storage/link"
    func_tarb; func_save || :
    test "$result" = 0; test -s "$mtd_part_dev"
    cp "$mtd_part_dev" "$t/original"
    func_tarb; func_save || :
    test "$(wc -l < "$t/writes")" -eq 1
    echo 'PASS archive and unchanged-write suppression'
    printf 'new\n' >> "$dir_storage/start_script.sh"
    touch "$t/fail"; func_tarb; func_save || :
    test "$result" = 1; test ! -e "$hsh"; cmp "$t/original" "$mtd_part_dev"
    rm "$t/fail"; result=0
    func_tarb; func_save || :
    test "$result" = 0; test "$(wc -l < "$t/writes")" -eq 2
    echo 'PASS failed write preserves mock flash and retries'
    cp "$mtd_part_dev" "$t/second"
    result=0; mtd_part_size=16
    printf 'changed\n' >> "$dir_storage/start_script.sh"
    func_tarb; func_save || :
    test "$result" = 1; cmp "$t/second" "$mtd_part_dev"
    test ! -e "$hsh"
    echo 'PASS capacity failure does not write flash'
    result=0; mtd_part_size=524288
    mv "$dir_storage" "$t/old"; mkdir "$dir_storage"
    func_load
    test "$result" = 0; test -f "$dir_storage/.hidden"
    test -L "$dir_storage/link"; grep -qx identity "$dir_storage/ynet-overlay/identity"
    echo 'PASS archive reload including hidden file and symlink'
    # Legacy layout fixture: no overlay metadata, native start_script.sh.
    mkdir "$t/legacy"; printf 'legacy\n' > "$t/legacy/start_script.sh"
    tar -cjf "$tbz" -C "$t/legacy" start_script.sh
    overlay_stop_for_storage() { :; }; func_stop_apps() { :; }; func_start_apps() { :; }
    # Inject second rename failure and require original directory to be restored.
    mv() { if [ "$1" = "$dir_storage.ynet-new" ]; then return 1; fi; command mv "$@"; }
    result=0; if func_restore; then exit 1; fi
    test "$result" = 1; test -f "$dir_storage/.hidden"; test ! -e "$dir_storage.ynet-old"
    test ! -e "$dir_storage.ynet-new"; unset -f mv
    result=0; func_restore
    test "$result" = 0; grep -qx legacy "$dir_storage/start_script.sh"
    test ! -e "$dir_storage.ynet-old"
    echo 'PASS legacy restore and rename rollback'
    printf 'invalid archive data\n' > "$tbz"; result=0
    if func_restore; then exit 1; fi
    grep -qx legacy "$dir_storage/start_script.sh"
    echo 'PASS corrupt restore preserves live data'
)
# Compile the actual native firewall helpers with stubbed paths; no router required.
python3 - "$t" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1])
src=pathlib.Path('trunk/user/rc/firewall_ex.c').read_text()
helpers=src[src.index('static int ynet_fw_lock(void)'):src.index('static void ynet_fw_changed(void)')]
helpers=helpers.replace('"/tmp/ynet-firewall.lock"', '"'+str(p/'native.lock')+'"')
(p/'native.c').write_text('#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <unistd.h>\n#include <errno.h>\n#include <fcntl.h>\n#include <sys/file.h>\n#include <assert.h>\nstatic int owned, installed;\n#define usleep(x) ((void)0)\nstatic int check_if_file_exist(const char *p){ return strstr(p,"zt.owned") ? owned : installed; }\n'+helpers+'''
int main(void) {
    char b[1024]; FILE *f=tmpfile(); assert(f);
    ynet_fw_fallback(f); assert(ftell(f)==0);
    owned=1; ynet_fw_fallback(f); rewind(f);
    size_t n=fread(b,1,sizeof(b)-1,f); b[n]=0;
    assert(strstr(b,"YNET_NATIVE_GUARD"));
    assert(strstr(b,"-A INPUT -i zt+"));
    assert(strstr(b,"-A FORWARD -o zt+"));
    fclose(f); assert(ynet_fw_lock()==-1); ynet_fw_unlock(-1);
    installed=1;
    int fd=ynet_fw_lock(); assert(fd>=0);
    assert(ynet_fw_lock()==-2); ynet_fw_unlock(fd);
    fd=ynet_fw_lock(); assert(fd>=0); ynet_fw_unlock(fd);
    return 0;
}
''')
rc=pathlib.Path('trunk/user/rc/rc.c').read_text()
flash=rc[rc.index('flash_firmware(void)'):rc.index('storage_load_time(void)')]
assert flash.index('firmware flash aborted') < flash.index('stop_misc()') < flash.index('FW_MTD_NAME')
assert 'timeout -t 60' in flash and 'return;' in flash[:flash.index('stop_misc()')]
PY
gcc -Wall -Wextra "$t/native.c" -o "$t/native"
"$t/native"
echo 'PASS native fallback gating and upgrade abort ordering'
