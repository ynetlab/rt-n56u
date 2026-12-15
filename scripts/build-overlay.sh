#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Build exact upstream commits; no firmware runtime downloads.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/overlay-bin"
mkdir -p "$out"
# MI-R4A needs no Go toolchain or FRPC build. Default builds both components.
case "${1:-all}" in
    MI-R4A) build_frpc=0;;
    MI-R3G|all) build_frpc=1;;
    *) echo "Usage: $0 [MI-R4A|MI-R3G|all]" >&2; exit 2;;
esac
binaries=(zerotier-one)
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
stage="$work/bin"
mkdir "$stage"
# Reject stale outputs after any failed build; callers must verify manifest.
rm -f "$out/SHA256SUMS" "$out/zerotier-one" "$out/frpc"
checkout() {
    git init -q "$3"
    git -C "$3" remote add origin "$1"
    git -C "$3" fetch --depth=1 origin "$2"
    git -C "$3" checkout --detach FETCH_HEAD
    test "$(git -C "$3" rev-parse HEAD)" = "$2"
}
: "${ZT_CROSS_PREFIX:?Set ZT_CROSS_PREFIX to the absolute MIPS little-endian C/C++ compiler prefix}"
cc="${ZT_CROSS_PREFIX}gcc"
cxx="${ZT_CROSS_PREFIX}g++"
strip="${ZT_CROSS_PREFIX}strip"
"$cc" -dumpmachine | grep -q '^mipsel'
checkout https://github.com/zerotier/ZeroTierOne.git fe29cd88886e4f58547ba7f740b2d73eb49ab222 "$work/zt"
test "$(grep -Fc 'ifeq ($(wildcard /usr/include/natpmp.h),)' "$work/zt/make-linux.mk")" = 1
sed -i 's@ifeq ($(wildcard /usr/include/natpmp.h),)@ifeq (1,1)@' "$work/zt/make-linux.mk"
LDLIBS="-latomic" make -C "$work/zt" -j"${JOBS:-2}" CC="$cc" CXX="$cxx" ZT_STATIC=1 ZT_EMBEDDED=1 ZT_OTEL=0 ZT_CONTROLLER=0 MINIUPNPC_IS_NEW_ENOUGH=0 CFLAGS="-Os -mips32r2 -msoft-float -fstack-protector" CXXFLAGS="-Os -mips32r2 -msoft-float -fstack-protector" LDFLAGS="-static -msoft-float" one
"$strip" "$work/zt/zerotier-one"
install -m755 "$work/zt/zerotier-one" "$stage/zerotier-one"
if [ "$build_frpc" = 1 ]; then
checkout https://github.com/fatedier/frp.git 2a7aa69890690229f9c0e67e1d360ee094a56c84 "$work/frp"
# Restrict the router's FRPC admin API to a password-protected loopback listener.
# Apply the same policy to config verification, client startup and status commands.
python3 - "$work/frp" <<'PY'
import pathlib,sys
root=pathlib.Path(sys.argv[1])
targets={
 "cmd/frpc/sub/root.go": ('if isLegacyFormat {', 'if err := ynetAdminPolicy(cfg); err != nil { return err }\n\tif isLegacyFormat {'),
 "cmd/frpc/sub/verify.go": ('warning, err := validation.ValidateAllClientConfig(cliCfg, proxyCfgs, visitorCfgs)', 'if err := ynetAdminPolicy(cliCfg); err != nil { fmt.Println(err); os.Exit(1) }\n\t\twarning, err := validation.ValidateAllClientConfig(cliCfg, proxyCfgs, visitorCfgs)'),
 "cmd/frpc/sub/admin.go": ('if cfg.WebServer.Port <= 0 {', 'if err := ynetAdminPolicy(cfg); err != nil { fmt.Println(err); os.Exit(1) }\n\t\t\tif cfg.WebServer.Port <= 0 {'),
}
for rel,(old,new) in targets.items():
    p=root/rel
    text=p.read_text()
    if text.count(old)!=1:
        raise SystemExit("FRP upstream patch anchor mismatch: "+rel)
    p.write_text(text.replace(old,new))
(root/"cmd/frpc/sub/ynet_admin.go").write_text("""package sub
import (
 "fmt"
 v1 "github.com/fatedier/frp/pkg/config/v1"
)
func ynetAdminPolicy(cfg *v1.ClientCommonConfig) error {
 if cfg.WebServer.Port <= 0 { return nil }
 if cfg.WebServer.Addr != "127.0.0.1" && cfg.WebServer.Addr != "::1" {
  return fmt.Errorf("router FRPC admin API must bind to loopback")
 }
 if cfg.WebServer.User == "" || len(cfg.WebServer.Password) < 12 {
  return fmt.Errorf("router FRPC admin API requires a username and password of at least 12 characters")
 }
 return nil
}
""")
PY
(
    cd "$work/frp"
    export CGO_ENABLED=0 GOOS=linux GOARCH=mipsle GOMIPS=softfloat GOTOOLCHAIN=local
    export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
    go mod verify
    go build -mod=readonly -trimpath -ldflags="-s -w" -tags frpc -o "$stage/frpc" ./cmd/frpc
)
binaries+=(frpc)
fi
for name in "${binaries[@]}"; do
    binary="$stage/$name"
    LC_ALL=C readelf -h "$binary" | grep -q 'ELF32'
    LC_ALL=C readelf -h "$binary" | grep -q 'little endian'
    LC_ALL=C readelf -h "$binary" | grep -q 'MIPS'
    if LC_ALL=C readelf -A "$binary" | grep -Ei "FP ABI:.*(hard|double|single)"; then echo "Hard-float binary rejected: $binary" >&2; exit 1; fi
    if LC_ALL=C readelf -l "$binary" | grep -q 'INTERP'; then echo "Unexpected dynamic binary: $binary" >&2; exit 1; fi
done
(cd "$stage" && sha256sum "${binaries[@]}" > SHA256SUMS)
for name in "${binaries[@]}"; do install -m755 "$stage/$name" "$out/$name"; done
install -m644 "$stage/SHA256SUMS" "$out/SHA256SUMS"
