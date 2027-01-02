#!/bin/sh
# Test the actual migration script against a fake flash, never host MTD.
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export T
mkdir -p "$T"/bin "$T"/etc/storage "$T"/etc_ro "$T"/tmp/hashes "$T"/dev "$T"/proc "$T"/home/root/.ssh
# Rewrite only paths to a private test tree; keep real fill, archive and
# readback logic. The boot-stage snippet stops before all mount operations.
python3 - "$T" <<'PY'
import pathlib,sys
t=pathlib.Path(sys.argv[1])
p=pathlib.Path('trunk/user/scripts')
for name in ['mtd_storage.sh','reset_ss.sh','dev_init.sh']:
    s=(p/name).read_text()
    if name=='dev_init.sh':
        s=s.split('mount -t proc proc /proc',1)[0]+'\nexit 99\n'
    for prefix in ['/etc/storage','/etc_ro/','/tmp/','/dev/mtdblock','/proc/mtd','/home/root/.ssh']:
        s=s.replace(prefix,str(t)+prefix)
    # The real default start script tunes procfs; keep its contents in the
    # archive but never run it on the host.
    if name=='dev_init.sh':
        s=s.replace('\t'+str(t)+'/etc/storage/start_script.sh\n','\tprintf "native-start\\n" >> "$T/boot.log"\n')
    out=t/'bin'/name
    out.write_text(s)
    out.chmod(0o755)
PY
export PATH="$T/bin:$PATH"
cat > "$T/bin/mtd_write" <<'SH'
#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$T/mtd.log"
case "$*" in
    'erase Storage')
        [ ! -f "$T/fail-erase" ] || exit 1
        : > "$T/flash"
        ;;
    '-n write '*" Storage")
        [ ! -f "$T/fail-write" ] || exit 1
        [ ! -s "$T/flash" ] || exit 1
        cp "$3" "$T/flash"
        if [ -f "$T/corrupt" ]; then printf BAD > "$T/flash"; fi
        ;;
    *) echo "Unexpected MTD operation: $*" >&2; exit 99;;
esac
SH
chmod +x "$T/bin/mtd_write"
ln -s "$T/flash" "$T/dev/mtdblock5"
ln -s "$T/flash" "$T/dev/mtdblock7"
fresh() {
    rm -rf "$T/etc/storage"
    mkdir -p "$T/etc/storage"
    rm -f "$T/tmp/hashes/storage_md5" "$T/mtd.log" "$T/boot.log" "$T/fail-erase" "$T/fail-write" "$T/corrupt"
    mkdir -p "$T/legacy"
    printf '#!/bin/sh\nexit 99\n' > "$T/legacy/start_script.sh"
    printf 'old-plugin\n' > "$T/legacy/hiboy-only"
    tar -cjf "$T/flash" -C "$T/legacy" .
}
layout() {
    printf 'dev: size erasesize name\nmtd1: 00010000 00010000 "Config"\n%s: %s %s "Storage"\n' "$1" "$2" "$3" > "$T/proc/mtd"
}
for board in MI-R4A MI-R3G; do
    fresh
    case "$board" in
        MI-R4A) layout mtd5 00080000 00010000;;
        MI-R3G) layout mtd7 00400000 00020000;;
    esac
    dev_init.sh --migration-first "$board"
    test "$(wc -l < "$T/mtd.log")" -eq 2
    grep -Fx 'erase Storage' "$T/mtd.log"
    grep -E '^-n write .+ Storage$' "$T/mtd.log"
    test ! -e "$T/etc/storage/hiboy-only"
    test "$(cat "$T/etc/storage/.ynet-hiboy-migration-v1")" = storage-v1
    rm -rf "$T/etc/storage"; mkdir "$T/etc/storage"
    rm -f "$T/mtd.log"
    dev_init.sh --migration-normal
    test ! -e "$T/mtd.log"
    test ! -e "$T/etc/storage/hiboy-only"
    test "$(cat "$T/etc/storage/.ynet-hiboy-migration-v1")" = storage-v1
done
# Old archive must be rejected even if NVRAM accidentally claims migration.
fresh; layout mtd5 00080000 00010000
if dev_init.sh --migration-normal; then exit 1; fi
test ! -e "$T/etc/storage/hiboy-only"
test ! -e "$T/mtd.log"
# Reject wrong geometry and duplicate partition labels without writing flash.
fresh; layout mtd5 00400000 00010000
if dev_init.sh --migration-first MI-R4A; then exit 1; fi
test ! -e "$T/mtd.log"
fresh; layout mtd5 00080000 00010000
printf 'mtd6: 00080000 00010000 "Storage"\n' >> "$T/proc/mtd"
if dev_init.sh --migration-first MI-R4A; then exit 1; fi
test ! -e "$T/mtd.log"
for fail in fail-erase fail-write corrupt; do
    fresh; layout mtd5 00080000 00010000
    touch "$T/$fail"
    if dev_init.sh --migration-first MI-R4A; then exit 1; fi
    test ! -e "$T/etc/storage/hiboy-only"
    test ! -e "$T/etc/storage/.ynet-hiboy-migration-v1"
    test -s "$T/etc/storage/start_script.sh"
done
# Assert integration order and that the normal upgrade is gated on readiness.
python3 - <<'PY'
from pathlib import Path
rc=Path('trunk/user/rc/rc.c').read_text()
init=Path('trunk/user/rc/init.c').read_text()
web=Path('trunk/user/httpd/web_ex.c').read_text()
assert init.index('init_nodes();') < init.index('migration_prepare();') < init.index('init_router();')
assert rc.index('migration_finalize(nvram_need_commit);') < rc.index('gen_ralink_config_2g(0);', rc.index('migration_finalize(nvram_need_commit);'))
assert 'if (!migration_ready() || nvram_commit() != 0 ||' in rc
assert 'migration_pending ? MIGRATION_STAGE1 : MIGRATION_READY' in rc
assert 'ynet_migration_state() == 2' in web
assert 'mount_rwfs_partition();' not in rc.replace('umount_rwfs_partition();','')
assert 'start_rwfs_optware();' not in rc
print('PASS: early migration, first and second boot, partition checks, error paths, and upgrade gating')
PY
