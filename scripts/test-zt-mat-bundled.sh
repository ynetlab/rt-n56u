#!/bin/sh
# Compile the firmware's exact legacy ebtables sources for the CI host.
# This catches userspace validation bugs masked by distribution ebtables.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cp -a trunk/user/ebtables/ebtables-2.0.10-4 "$tmp/ebtables"
make -C "$tmp/ebtables" static CC=cc CFLAGS='-O2 -fcommon' KERNEL_INCLUDES=/usr/include
test -x "$tmp/ebtables/static"
"$tmp/ebtables/static" --version
EBTABLES_BIN="$tmp/ebtables/static" sh scripts/test-zt-mat.sh
echo 'PASS actual bundled ebtables 2.0.10-4 userspace and bridge integration'
