#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
action="$1"
board="$2"
case "$board" in MI-R4A|MI-R3G) ;; *) exit 2;; esac
mkdir -p ci-logs
case "$action" in
preflight)
    grep -Fx 'CONFIG_FIRMWARE_INCLUDE_ZEROTIER=y' "trunk/configs/templates/$board.config"
    if [ "$board" = MI-R4A ]; then
        grep -Fx 'CONFIG_FIRMWARE_INCLUDE_FRPC=n' "trunk/configs/templates/$board.config"
    else
        grep -Fx 'CONFIG_FIRMWARE_INCLUDE_FRPC=y' "trunk/configs/templates/$board.config"
    fi
    grep -Fx 'CONFIG_FIRMWARE_INCLUDE_FRPS=n' "trunk/configs/templates/$board.config"
    grep -Fx 'CONFIG_TUN=y' "trunk/configs/boards/$board/kernel-3.4.x.config"
    grep -Fx 'CONFIG_FLOCK=y' trunk/configs/boards/busybox.config
    for app in TIMEOUT READLINK MKTEMP; do
        grep -F "func_enable_busybox_param \"CONFIG_$app\"" trunk/build_firmware_modify
    done
    git rev-parse HEAD
    ;;
toolchain-pin|toolchain)
    # Use only the release selected by the upstream build script. Verify the
    # repository-provided digest when present, or an operator-pinned SHA256.
    # Only the separate pin job can bootstrap an experimental first-use digest.
    archive="$RUNNER_TEMP/mipsel-linux-uclibc.tar.xz"
    metadata="$RUNNER_TEMP/padavan-toolchain-v1.1.json"
    curl --fail --silent --show-error --location --retry 3 \
      https://api.github.com/repos/hanwckf/padavan-toolchain/releases/tags/v1.1 -o "$metadata"
    url=$(jq -er '.assets[] | select(.name=="mipsel-linux-uclibc.tar.xz") | .browser_download_url' "$metadata")
    test "$url" = 'https://github.com/hanwckf/padavan-toolchain/releases/download/v1.1/mipsel-linux-uclibc.tar.xz'
    curl --fail --show-error --location --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$archive"
    digest=$(jq -r '.assets[] | select(.name=="mipsel-linux-uclibc.tar.xz") | .digest // ""' "$metadata")
    expected="${PADAVAN_TOOLCHAIN_SHA256:-}"
    trust="${PADAVAN_TOOLCHAIN_TRUST:-operator-or-upstream}"
    if [[ -z "$expected" && -f scripts/padavan-toolchain.sha256 ]]; then
        read -r expected _ < scripts/padavan-toolchain.sha256
        # This pin was recorded from the original release download, not signed upstream.
        trust=repository-pin-first-use-unverified
    fi
    if [[ -z "$expected" && "$digest" == sha256:* ]]; then expected="${digest#sha256:}"; trust=upstream-digest; fi
    if [[ -n "$expected" ]]; then
        [[ "$expected" =~ ^[a-fA-F0-9]{64}$ ]]
        printf '%s  %s\n' "$expected" "$archive" | sha256sum --check -
        echo "Toolchain matches expected SHA256; trust=$trust" | tee ci-logs/toolchain-trust.txt
    elif [[ "$action" == toolchain-pin && "${GITHUB_EVENT_NAME:-}" == push && "${GITHUB_REF:-}" == refs/heads/feature/zerotier-frp ]] && grep -Fxq 'BOOTSTRAP_PADAVAN_TOOLCHAIN=1' .github/build-request.txt; then
        expected=$(sha256sum "$archive" | cut -d' ' -f1)
        trust=first-use-unverified
        echo "EXPERIMENTAL first-use SHA256, not independently authenticated" | tee ci-logs/toolchain-trust.txt
    else
        echo "Missing trusted toolchain SHA256; set PADAVAN_TOOLCHAIN_SHA256" >&2
        exit 1
    fi
    sha256sum "$archive" | tee ci-logs/toolchain-sha256.txt
    if [[ "$action" == toolchain-pin ]]; then
        printf 'sha256=%s\ntrust=%s\n' "$expected" "$trust" >> "$GITHUB_OUTPUT"
        exit 0
    fi
    mkdir -p toolchain-mipsel/toolchain-3.4.x
    tar -xJf "$archive" --no-same-owner -C toolchain-mipsel/toolchain-3.4.x
    tc="$root/toolchain-mipsel/toolchain-3.4.x/bin/mipsel-linux-uclibc-gcc"
    test -x "$tc"
    "$tc" --version
    "$tc" -dumpmachine | grep '^mipsel'
    ;;
zt-toolchain)
    # Official OpenWrt MT7621 standalone toolchain; only used for static ZT.
    # Never replace Padavan kernel, Wi-Fi drivers or native uClibc toolchain.
    file=openwrt-toolchain-24.10.8-ramips-mt7621_gcc-13.3.0_musl.Linux-x86_64.tar.zst
    sha=851d2bc29d29786200f83435e7b0bcc14b1beb8e096ce4c0ce070109932607ca
    archive="$RUNNER_TEMP/$file"
    curl --fail --show-error --location --retry 3 --proto '=https' --proto-redir '=https' "https://downloads.openwrt.org/releases/24.10.8/targets/ramips/mt7621/$file" -o "$archive"
    printf '%s  %s\n' "$sha" "$archive" | sha256sum -c -
    mkdir -p "$RUNNER_TEMP/zt-toolchain"
    tar --zstd -xf "$archive" --no-same-owner -C "$RUNNER_TEMP/zt-toolchain"
    cc=$(find "$RUNNER_TEMP/zt-toolchain" -name mipsel-openwrt-linux-musl-gcc | head -n 1)
    if [ -z "$cc" ]; then cc=$(find "$RUNNER_TEMP/zt-toolchain" -name mipsel-openwrt-linux-gcc | head -n 1); fi
    test -x "$cc"
    test -x "$(dirname "$cc")/$(basename "$cc" gcc)g++"
    printf 'ZT_CROSS_PREFIX=%s\nSTAGING_DIR=%s\n' "$(dirname "$cc")/$(basename "$cc" gcc)" "$(dirname "$(dirname "$cc")")" >> "$GITHUB_ENV"
    echo "$sha $file" > ci-logs/zt-toolchain-sha256.txt
    ;;
overlay)
    (cd overlay-bin && sha256sum -c SHA256SUMS)
    binaries=(overlay-bin/zerotier-one)
    if [ "$board" = MI-R3G ]; then binaries+=(overlay-bin/frpc); else test ! -e overlay-bin/frpc; fi
    for p in "${binaries[@]}"; do
        readelf -h -A -n "$p" | tee "ci-logs/$(basename "$p").elf.txt"
        readelf -h "$p" | grep -q 'ELF32'
        readelf -h "$p" | grep -q 'little endian'
        readelf -h "$p" | grep -q 'MIPS'
        if readelf -l "$p" | grep -q INTERP; then echo "not static: $p"; exit 1; fi
        # A glibc ABI note can prove an incompatible minimum, not compatibility.
        python3 - "$p" <<'PY'
import re, subprocess, sys
notes=subprocess.check_output(["readelf","-n",sys.argv[1]],text=True)
for v in re.findall(r"OS: Linux, ABI: (\d+\.\d+\.\d+)",notes):
    if tuple(map(int,v.split("."))) > (3,4,0):
        raise SystemExit(f"Kernel ABI {v} exceeds Linux 3.4")
PY
    done
    qemu-mipsel -cpu 24Kc overlay-bin/zerotier-one -v
    if [ "$board" = MI-R3G ]; then qemu-mipsel -cpu 24Kc overlay-bin/frpc -v; fi
    ;;
package)
    rom=trunk/romfs
    for p in usr/bin/zerotier-one usr/bin/ynet-mdns usr/bin/ynet-mdns6 usr/bin/ynet-miot usr/bin/ynet-netcheck usr/bin/ynet-overlay \
      www/Advanced_ZeroTier_Content.asp www/jquery.js www/state.js www/general.js www/popup.js \
      www/bootstrap/js/bootstrap.min.js www/bootstrap/css/bootstrap.min.css www/bootstrap/css/main.css \
      www/bootstrap/img/loading_bg.png; do test -s "$rom/$p"; done
    # The AP-client IPv4 correction needs the actual userspace binary and kernel modules.
    test -s "$rom/bin/ebtables"
    for mod in ebtables ebtable_nat ebt_ip ebt_redirect; do
        find "$rom/lib/modules" -name "$mod.ko" -print | grep -q .
    done
    for ext in --redirect-target --ip-dst; do
        strings "$rom/bin/ebtables" | grep -F -- "$ext" >/dev/null
    done
    for app in READLINK MKTEMP TIMEOUT FLOCK; do
        grep -Fx "CONFIG_$app=y" trunk/user/busybox/busybox-1.24.x/.config
    done
    for app in readlink mktemp timeout flock; do
        find "$rom" -name "$app" -print | grep -q .
    done
    test ! -e "$rom/usr/bin/frps"
    if [ "$board" = MI-R3G ]; then
        test -s "$rom/usr/bin/frpc" && test -s "$rom/www/Advanced_FRP_Content.asp"
    else
        test ! -e "$rom/usr/bin/frpc" && test ! -e "$rom/www/Advanced_FRP_Content.asp"
    fi
    for p in zerotier-cli zerotier-idtool; do test "$(readlink "$rom/usr/bin/$p")" = zerotier-one; done
    cmp overlay-bin/zerotier-one "$rom/usr/bin/zerotier-one"
    if [ "$board" = MI-R3G ]; then cmp overlay-bin/frpc "$rom/usr/bin/frpc"; fi
    # Check the exact board layout, not total flash size. The upstream image
    # Makefile prints payload limits; it does not reliably reject overflow.
    python3 - "$board" <<'PY'
from pathlib import Path
import struct, sys, zlib
board=sys.argv[1]
cfg={}
for line in Path("trunk/linux-3.4.x/.config").read_text().splitlines():
    if line.startswith("CONFIG_") and "=" in line:
        k,v=line.split("=",1);cfg[k]=v
if board=="MI-R4A":
    assert cfg["CONFIG_RT2880_FLASH_16M"]=="y"
    limit=16*1024*1024-320*1024-int(cfg["CONFIG_MTD_STORE_PART_SIZ"],0)
else:
    assert cfg["CONFIG_MTD_NAND_USE_XIAOMI_PART"]=="y"
    limit=min(int(cfg["CONFIG_MTD_FIRMWARE_PART_SIZ"],0),33554432)
files=list(Path("trunk/images").glob("*.trx"))
if len(files)!=1: raise SystemExit(f"Expected exactly one TRX, got {files}")
p=files[0]
if not p.name.startswith(board+"_"): raise SystemExit("Wrong board image")
b=p.read_bytes()
if len(b)<64 or len(b)>limit: raise SystemExit(f"Image size {len(b)} exceeds partition {limit}")
magic,hcrc,_,size,_,_,dcrc=struct.unpack(">7I",b[:28])
if magic!=0x27051956 or size!=len(b)-64: raise SystemExit("Bad image magic/length")
h=bytearray(b[:64]);h[4:8]=b"\0"*4
if zlib.crc32(h)!=hcrc or zlib.crc32(b[64:])!=dcrc: raise SystemExit("Bad image CRC")
print(f"{board}: {p.name}, {len(b)} / {limit} bytes ({len(b)/limit:.1%})")
Path("ci-logs/image-size.txt").write_text(f"{board}: {len(b)} / {limit} bytes\n")
PY
    mkdir -p ci-output
    cp trunk/images/*.trx ci-output/
    cp ci-logs/image-size.txt ci-logs/toolchain-{sha256,trust}.txt ci-logs/zt-toolchain-sha256.txt ci-output/
    cp "trunk/configs/templates/$board.config" ci-output/
    git rev-parse HEAD > ci-output/SOURCE-COMMIT
    printf '%s\n' 'EXPERIMENTAL: not hardware-tested. Do not flash without recovery and board verification. Review toolchain-trust.txt; first-use-unverified is not a publisher-authenticated checksum.' > ci-output/READ-ME-FIRST.txt
    (cd ci-output && sha256sum ./*.trx > SHA256SUMS)
    ;;
*) exit 2;;
esac
