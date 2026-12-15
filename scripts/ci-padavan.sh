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
    grep -Fx 'CONFIG_FIRMWARE_INCLUDE_FRPC=y' "trunk/configs/templates/$board.config"
    grep -Fx 'CONFIG_TUN=y' "trunk/configs/boards/$board/kernel-3.4.x.config"
    grep -Fx 'CONFIG_FLOCK=y' trunk/configs/boards/busybox.config
    grep -Fx 'CONFIG_TIMEOUT=y' trunk/configs/boards/busybox.config
    git rev-parse HEAD
    ;;
toolchain)
    # Use only the release selected by the upstream build script. Verify the
    # repository-provided digest when present, or an operator-pinned SHA256.
    # A legacy asset without either is allowed for this experimental CI only.
    archive="$RUNNER_TEMP/mipsel-linux-uclibc.tar.xz"
    metadata="$RUNNER_TEMP/padavan-toolchain-v1.1.json"
    curl --fail --silent --show-error --location --retry 3 \
      https://api.github.com/repos/hanwckf/padavan-toolchain/releases/tags/v1.1 -o "$metadata"
    url=$(jq -er '.assets[] | select(.name=="mipsel-linux-uclibc.tar.xz") | .browser_download_url' "$metadata")
    test "$url" = 'https://github.com/hanwckf/padavan-toolchain/releases/download/v1.1/mipsel-linux-uclibc.tar.xz'
    curl --fail --show-error --location --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$archive"
    digest=$(jq -r '.assets[] | select(.name=="mipsel-linux-uclibc.tar.xz") | .digest // ""' "$metadata")
    expected="${PADAVAN_TOOLCHAIN_SHA256:-}"
    if [[ -z "$expected" && "$digest" == sha256:* ]]; then expected="${digest#sha256:}"; fi
    if [[ -n "$expected" ]]; then
        [[ "$expected" =~ ^[a-fA-F0-9]{64}$ ]]
        printf '%s  %s\n' "$expected" "$archive" | sha256sum --check -
        echo "Upstream toolchain digest verified" | tee ci-logs/toolchain-trust.txt
    else
        echo "::warning::Legacy upstream toolchain has no pinned digest; experimental build only."
        echo "UNVERIFIED upstream toolchain digest; HTTPS download only" | tee ci-logs/toolchain-trust.txt
    fi
    sha256sum "$archive" | tee ci-logs/toolchain-sha256.txt
    mkdir -p toolchain-mipsel/toolchain-3.4.x
    tar -xJf "$archive" --no-same-owner -C toolchain-mipsel/toolchain-3.4.x
    tc="$root/toolchain-mipsel/toolchain-3.4.x/bin/mipsel-linux-uclibc-gcc"
    test -x "$tc"
    "$tc" --version
    "$tc" -dumpmachine | grep '^mipsel'
    ;;
overlay)
    (cd overlay-bin && sha256sum -c SHA256SUMS)
    for p in overlay-bin/zerotier-one overlay-bin/frpc; do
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
    qemu-mipsel -cpu 24Kf overlay-bin/zerotier-one -v
    qemu-mipsel -cpu 24Kf overlay-bin/frpc -v
    ;;
package)
    rom=trunk/romfs
    for p in usr/bin/zerotier-one usr/bin/frpc usr/bin/ynet-mdns usr/bin/ynet-overlay \
      www/Advanced_ZeroTier_Content.asp www/Advanced_FRP_Content.asp; do test -s "$rom/$p"; done
    for p in zerotier-cli zerotier-idtool; do test "$(readlink "$rom/usr/bin/$p")" = zerotier-one; done
    cmp overlay-bin/zerotier-one "$rom/usr/bin/zerotier-one"
    cmp overlay-bin/frpc "$rom/usr/bin/frpc"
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
    cp ci-logs/image-size.txt ci-logs/toolchain-{sha256,trust}.txt ci-output/
    cp "trunk/configs/templates/$board.config" ci-output/
    git rev-parse HEAD > ci-output/SOURCE-COMMIT
    printf '%s\n' 'EXPERIMENTAL: not hardware-tested. Do not flash without recovery and board verification.' > ci-output/READ-ME-FIRST.txt
    (cd ci-output && sha256sum ./*.trx > SHA256SUMS)
    ;;
*) exit 2;;
esac
