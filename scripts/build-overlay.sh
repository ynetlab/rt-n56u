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
# OpenWrt's GCC specs may omit libgcc_eh during static linking.
# Resolve libraries from this compiler only. Test the real exception,
# thread and 64-bit atomic ABI before building any ZeroTier objects.
cat > "$work/abi.cc" <<'CPP'
#include <atomic>
#include <thread>
#include <stdexcept>
static std::atomic<unsigned long long> counter{0};
int main() {
    std::thread t([]{counter.fetch_add(1);}); t.join();
    try { if(counter.load() == 1) throw std::runtime_error("probe"); }
    catch(const std::runtime_error &) { return 0; }
    return 1;
}
CPP
flags=(-std=c++17 -mips32r2 -msoft-float -pthread -static -static-libgcc)
linklibs=()
linked=0
"$cxx" --version
"$cxx" -mips32r2 -msoft-float -print-search-dirs
for name in default libgcc_eh.a libgcc_pic.a libgcc.a; do
    if [[ "$name" == default ]]; then
        linklibs=(-latomic)
    else
        lib=$("$cxx" -mips32r2 -msoft-float -print-file-name="$name")
        if [[ ! -f "$lib" ]]; then echo "Static archive not present: $name"; continue; fi
        echo "Testing static unwind archive: $lib"
        # Explicitly group libstdc++, libc and the runtime archive after
        # the input objects, since GCC's automatic library order varies.
        linklibs=(-Wl,--start-group -lstdc++ -latomic "$lib" -lgcc -lc -lm -Wl,--end-group)
    fi
    if "$cxx" "${flags[@]}" "$work/abi.cc" "${linklibs[@]}" -o "$work/abi" > "$work/abi-link.log" 2>&1; then
        linked=1
        echo "Static C++ ABI probe linked using: $name"
        break
    fi
    tail -n 8 "$work/abi-link.log"
done
if [[ "$linked" != 1 ]]; then
    cat "$work/abi-link.log" >&2
    echo "No usable static C++ exception runtime in the selected toolchain" >&2
    exit 1
fi
LC_ALL=C readelf -A "$work/abi" | grep -Ei 'FP ABI:.*soft float' >/dev/null
if LC_ALL=C readelf -l "$work/abi" | grep -q INTERP || LC_ALL=C readelf -d "$work/abi" | grep -q NEEDED; then exit 1; fi
if command -v qemu-mipsel >/dev/null; then
    qemu-mipsel -cpu 24Kc "$work/abi"
fi
# Feed the exact libraries that passed the ABI probe to the final link.
echo "ZeroTier static link libraries: ${linklibs[*]}"
checkout https://github.com/zerotier/ZeroTierOne.git fe29cd88886e4f58547ba7f740b2d73eb49ab222 "$work/zt"
python3 "$root/scripts/patch-zt-tap.py" "$work/zt"
test "$(grep -Fc 'ifeq ($(wildcard /usr/include/natpmp.h),)' "$work/zt/make-linux.mk")" = 1
sed -i 's@ifeq ($(wildcard /usr/include/natpmp.h),)@ifeq (1,1)@' "$work/zt/make-linux.mk"
# 1.16.2 defines OTEL_INSTALL_DIR with the ext/ prefix already.
test -f "$work/zt/ext/opentelemetry-cpp-api-only/include/opentelemetry/version.h"
test "$(grep -Fc 'ext/${OTEL_INSTALL_DIR}/include/opentelemetry/version.h' "$work/zt/make-linux.mk")" = 2
sed -i 's@ext/${OTEL_INSTALL_DIR}/include/opentelemetry/version.h@${OTEL_INSTALL_DIR}/include/opentelemetry/version.h@g' "$work/zt/make-linux.mk"
LDLIBS="${linklibs[*]}" make -C "$work/zt" -j"${JOBS:-2}" CC="$cc" CXX="$cxx" ZT_STATIC=1 ZT_EMBEDDED=1 ZT_OTEL=0 ZT_CONTROLLER=0 MINIUPNPC_IS_NEW_ENOUGH=0 CFLAGS="-Os -mips32r2 -msoft-float -fstack-protector" CXXFLAGS="-Os -mips32r2 -msoft-float -fstack-protector" LDFLAGS="-static -static-libgcc -msoft-float" one selftest
# Validate the actual MIPS crypto/packet implementation, not only its version.
# CI provides qemu-user and root for an isolated network namespace.
if command -v qemu-mipsel >/dev/null; then
    qemu=$(command -v qemu-mipsel)
    timeout 600 "$qemu" -cpu 24Kc "$work/zt/zerotier-selftest"
    "$cxx" "${flags[@]}" -Os "$root/scripts/test-zt-tap.cpp" "${linklibs[@]}" -o "$work/tap-test"
    "$qemu" -cpu 24Kc "$work/tap-test"
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
        sudo modprobe tun || test -c /dev/net/tun
        test -c /dev/net/tun
        sudo unshare --net timeout 30 "$qemu" -cpu 24Kc "$work/tap-test" --real
    fi
elif [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    echo "Missing qemu-mipsel; required data-plane tests cannot run" >&2
    exit 1
fi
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
 "cmd/frpc/sub/root.go": ('if isLegacyFormat {', 'if err := ynetAdminPolicy(cfg, proxyCfgs); err != nil { return err }\n\tif isLegacyFormat {'),
 "cmd/frpc/sub/verify.go": ('warning, err := validation.ValidateAllClientConfig(cliCfg, proxyCfgs, visitorCfgs)', 'if err := ynetAdminPolicy(cliCfg, proxyCfgs); err != nil { fmt.Println(err); os.Exit(1) }\n\t\twarning, err := validation.ValidateAllClientConfig(cliCfg, proxyCfgs, visitorCfgs)'),
 "cmd/frpc/sub/admin.go": ('cfg, _, _, _, err := config.LoadClientConfig(cfgFile, strictConfigMode)', 'cfg, proxyCfgs, _, _, err := config.LoadClientConfig(cfgFile, strictConfigMode)'),
}
for rel,(old,new) in targets.items():
    p=root/rel
    text=p.read_text()
    if text.count(old)!=1:
        raise SystemExit("FRP upstream patch anchor mismatch: "+rel)
    p.write_text(text.replace(old,new))
p=root/"cmd/frpc/sub/admin.go"
text=p.read_text()
old="if cfg.WebServer.Port <= 0 {"
assert text.count(old)==1
p.write_text(text.replace(old,"if err := ynetAdminPolicy(cfg, proxyCfgs); err != nil { fmt.Println(err); os.Exit(1) }\n\t\t\t"+old))
# The optional admin listener is only for local status. Remove mutation and
# config-disclosure routes; all config changes go through our local transaction.
p=root/"client/admin_api.go"
text=p.read_text()
for line in [
 '\tsubRouter.HandleFunc("/api/reload", svr.apiReload).Methods("GET")\n',
 '\tsubRouter.HandleFunc("/api/stop", svr.apiStop).Methods("POST")\n',
 '\tsubRouter.HandleFunc("/api/config", svr.apiGetConfig).Methods("GET")\n',
 '\tsubRouter.HandleFunc("/api/config", svr.apiPutConfig).Methods("PUT")\n',
]:
    if text.count(line)!=1: raise SystemExit("FRP admin route anchor mismatch")
    text=text.replace(line,"")
p.write_text(text)
(root/"cmd/frpc/sub/ynet_admin.go").write_text("""package sub
import (
 "fmt"
 v1 "github.com/fatedier/frp/pkg/config/v1"
)
func ynetAdminPolicy(cfg *v1.ClientCommonConfig, proxies []v1.ProxyConfigurer) error {
 if cfg.WebServer.PprofEnable {
  return fmt.Errorf("router FRPC disables pprof debug endpoints")
 }
 for _, p := range proxies {
  switch c := p.(type) {
  case *v1.HTTPProxyConfig:
   if c.RouteByHTTPUser != "" { return fmt.Errorf("routeByHTTPUser disabled on pinned FRP; see CVE-2026-40910") }
  case *v1.TCPMuxProxyConfig:
   if c.RouteByHTTPUser != "" { return fmt.Errorf("routeByHTTPUser disabled on pinned FRP") }
  }
 }
 if cfg.WebServer.Port <= 0 { return nil }
 if cfg.WebServer.Addr != "127.0.0.1" && cfg.WebServer.Addr != "::1" {
  return fmt.Errorf("router FRPC admin API must bind to loopback")
 }
 if cfg.WebServer.User == "" || len(cfg.WebServer.Password) < 12 {
  return fmt.Errorf("router FRPC admin API requires a username and password of at least 12 characters")
 }
 if cfg.WebServer.TLS != nil { return fmt.Errorf("router status CLI expects loopback HTTP") }
 for _, p := range proxies {
  base := p.GetBaseConfig()
  if base.LocalPort == cfg.WebServer.Port || base.Plugin.ClientPluginOptions != nil {
   return fmt.Errorf("disable local admin status before configuring same-port or plugin proxies")
  }
 }
 return nil
}
""")
# Guard flag-based client commands too (all normal starts call startService).
p=root/"cmd/frpc/sub/root.go"
text=p.read_text()
old="log.InitLogger(cfg.Log.To, cfg.Log.Level, int(cfg.Log.MaxDays), cfg.Log.DisablePrintColor)"
assert text.count(old)==1
p.write_text(text.replace(old,"if err := ynetAdminPolicy(cfg, proxyCfgs); err != nil { return err }\n\t"+old))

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
    if [ "$name" = zerotier-one ]; then LC_ALL=C readelf -A "$binary" | grep -Ei 'FP ABI:.*soft float' >/dev/null; fi
    if LC_ALL=C readelf -A "$binary" | grep -Ei "FP ABI:.*(hard|double|single)"; then echo "Hard-float binary rejected: $binary" >&2; exit 1; fi
    if LC_ALL=C readelf -l "$binary" | grep -q 'INTERP' || LC_ALL=C readelf -d "$binary" | grep -q 'NEEDED'; then echo "Unexpected dynamic binary: $binary" >&2; exit 1; fi
done
(cd "$stage" && sha256sum "${binaries[@]}" > SHA256SUMS)
for name in "${binaries[@]}"; do install -m755 "$stage/$name" "$out/$name"; done
install -m644 "$stage/SHA256SUMS" "$out/SHA256SUMS"
