#!/bin/bash
# Validate the already-packaged images, not a rebuild or a host-only mock.
# No host /proc, /sys or block/MTD device is mounted into either chroot.
set -euo pipefail
board=$1
migration=$(realpath "$2")
normal=$(realpath "$3")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export LC_ALL=C
case "$board" in
    MI-R4A) size=524288; hex=00080000; erase=00010000; idx=5; limit=15925248;;
    MI-R3G) size=4194304; hex=00400000; erase=00020000; idx=7; limit=25165824;;
    *) exit 2;;
esac
for flavor in migration normal; do
    case "$flavor" in migration) dir=$migration;; normal) dir=$normal;; esac
    img="$dir/$board"_'3.4.3.9-099.trx'
    python3 - "$img" "$board" "$limit" "$work/$flavor.squashfs" <<'PY'
import pathlib,struct,sys,zlib
p=pathlib.Path(sys.argv[1]); b=p.read_bytes(); board=sys.argv[2].encode()
magic,hcrc,_,size,_,_,dcrc=struct.unpack_from('>7I',b)
assert magic==0x27051956 and len(b)==size+64 and len(b)<=int(sys.argv[3])
h=bytearray(b[:64]); h[4:8]=b'\0'*4
assert zlib.crc32(h)==hcrc and zlib.crc32(b[64:])==dcrc
assert b[36:36+len(board)]==board
off=struct.unpack_from('>I',b,60)[0]
assert 64<off<len(b)-96 and b[off:off+4]==b'hsqs',(off,b[off:off+4])
used=struct.unpack_from('<Q',b,off+40)[0]
assert 96<=used<=len(b)-off
pathlib.Path(sys.argv[4]).write_bytes(b[off:off+used])
print(p, 'bytes=',len(b),'rootfs offset=',off,'squashfs bytes=',used,'sha256=',__import__('hashlib').sha256(b).hexdigest())
PY
    root="$work/$flavor"
    unsquashfs -no-progress -d "$root" "$work/$flavor.squashfs"
    # All host-device access is excluded. Only /dev/null and /dev/zero are
    # supplied; fake Storage is a regular file, never an actual MTD device.
    find "$root" -type b -o -type c | while IFS= read -r node; do rm -f "$node"; done
    mkdir -p "$root"/{dev,proc,sys,tmp/hashes,etc/storage,home/root/.ssh}
    rm -f "$root/dev/null" "$root/dev/zero"
    mknod "$root/dev/null" c 1 3
    mknod "$root/dev/zero" c 1 5
    chmod 666 "$root/dev/null" "$root/dev/zero"
    printf 'dev: size erasesize name\nmtd1: 00010000 00010000 "Config"\nmtd%s: %s %s "Storage"\n' "$idx" "$hex" "$erase" > "$root/proc/mtd"
    printf '%s\n' "$idx" > "$root/tmp/mtd-index"
    printf '%s\n' "$size" > "$root/tmp/mtd-size"
    # Native binaries from the exact images must execute under QEMU.
    chroot "$root" /bin/busybox sh -c 'echo "MIPS BusyBox shell OK"; command -v flock; command -v bzip2; command -v bzcat; command -v tar; command -v md5sum'
    test -x "$root/bin/mtd_write"
    mv "$root/bin/mtd_write" "$root/bin/mtd_write.real"
    # No MTD device nodes exist in the chroot: verify the bundled writer
    # returns a failure rather than accidentally succeeding on a file.
    if chroot "$root" /bin/mtd_write.real erase Storage; then
        echo "Unexpected success from real mtd_write without a device"; exit 1
    fi
    cat > "$root/bin/mtd_write" <<'SH'
#!/bin/sh
set -eu
flash=/dev/mtdblock$(cat /tmp/mtd-index)
size=$(cat /tmp/mtd-size)
printf '%s\n' "$*" >> /tmp/mtd.log
case "$*" in
    'erase Storage')
        [ ! -e /tmp/fail-erase ] || exit 1
        : > "$flash"
        ;;
    '-n write '*" Storage")
        [ ! -e /tmp/fail-write ] || exit 1
        [ ! -s "$flash" ] || exit 1
        cp "$3" "$flash"
        [ ! -e /tmp/corrupt ] || printf BAD > "$flash"
        # Match physical flash trailing erased bytes.
        len=$(stat -c %s "$flash")
        [ "$len" -le "$size" ]
        { dd if=/dev/zero bs=4096 count=$(((size-len)/4096)) 2>/dev/null; dd if=/dev/zero bs=1 count=$(((size-len)%4096)) 2>/dev/null; } | tr '\000' '\377' >> "$flash"
        ;;
    *) echo "Unexpected write request $*" >&2; exit 99;;
esac
SH
    chmod 755 "$root/bin/mtd_write"
done

m="$work/migration"; n="$work/normal"
# Confirm code and UI actually made it into the packed root filesystem.
cmp "$m/sbin/dev_init.sh" trunk/user/scripts/dev_init.sh
cmp "$m/sbin/mtd_storage.sh" trunk/user/scripts/mtd_storage.sh
grep -q 'ynet_migration_state' "$m/www/Advanced_FirmwareUpgrade_Content.asp"
! grep -q 'ynet_migration_state' "$n/www/Advanced_FirmwareUpgrade_Content.asp"
strings "$m/sbin/rc" | grep -F '/tmp/ynet-hiboy-migration.ready' >/dev/null
! strings "$n/sbin/rc" | grep -F '/tmp/ynet-hiboy-migration.ready' >/dev/null
mkdir -p "$work/legacy"
printf '#!/bin/sh\ntouch /tmp/LEGACY_EXECUTED\nexit 99\n' > "$work/legacy/start_script.sh"
chmod 755 "$work/legacy/start_script.sh"
printf 'old plugin\n' > "$work/legacy/hiboy-only"
tar -cjf "$work/old.tar.bz2" -C "$work/legacy" .
fake_flash() {
    rm -rf "$m/etc/storage" "$m/tmp/storage-private"
    mkdir -p "$m/etc/storage" "$m/tmp/hashes"
    rm -f "$m/tmp/"{mtd.log,LEGACY_EXECUTED,fail-erase,fail-write,corrupt,.storage_locked} "$m/tmp/hashes/storage_md5"
    cp "$work/old.tar.bz2" "$m/dev/mtdblock$idx"
}
boot() {
    # This invokes the real shipped script with the real shipped shell and
    # applets. The early mount stage is intentionally not run in QEMU user-mode.
    chroot "$m" /bin/sh /sbin/dev_init.sh "$@"
}
fake_flash
boot --migration-first "$board"
test "$(wc -l < "$m/tmp/mtd.log")" = 2
grep -Fx 'erase Storage' "$m/tmp/mtd.log"
test ! -e "$m/tmp/LEGACY_EXECUTED"
test ! -e "$m/etc/storage/hiboy-only"
test "$(cat "$m/etc/storage/.ynet-hiboy-migration-v1")" = storage-v1
cp "$m/dev/mtdblock$idx" "$work/migrated.flash"
rm -rf "$m/etc/storage" "$m/tmp/storage-private"
mkdir -p "$m/etc/storage"
rm -f "$m/tmp/mtd.log"
boot --migration-normal
test ! -e "$m/tmp/mtd.log"
test ! -e "$m/tmp/LEGACY_EXECUTED"
test "$(cat "$m/etc/storage/.ynet-hiboy-migration-v1")" = storage-v1
# Model the second flash: ordinary image reads the exact migrated bytes
# with its unmodified MIPS loader, without migration-specific logic.
cp "$work/migrated.flash" "$n/dev/mtdblock$idx"
chroot "$n" /bin/sh /sbin/mtd_storage.sh load
test ! -e "$n/etc/storage/hiboy-only"
test "$(cat "$n/etc/storage/.ynet-hiboy-migration-v1")" = storage-v1
cmp "$n/etc/storage/start_script.sh" "$m/etc/storage/start_script.sh"
echo "PASS $board: exact MIPS scripts, full erase/write, persistent reload, ordinary-image load"
# Test legacy archive on a stale NVRAM migration marker and all injected failures.
fake_flash
if boot --migration-normal; then exit 1; fi
test ! -e "$m/tmp/LEGACY_EXECUTED"
test ! -e "$m/etc/storage/hiboy-only"
test ! -e "$m/tmp/mtd.log"
for failure in fail-erase fail-write corrupt; do
    fake_flash
    touch "$m/tmp/$failure"
    if boot --migration-first "$board"; then echo "Unexpected success: $failure"; exit 1; fi
    test ! -e "$m/tmp/LEGACY_EXECUTED"
    test ! -e "$m/etc/storage/hiboy-only"
    test ! -e "$m/etc/storage/.ynet-hiboy-migration-v1"
    test -s "$m/etc/storage/start_script.sh"
done
echo "PASS $board: stale archive, erase failure, write failure, readback corruption"
