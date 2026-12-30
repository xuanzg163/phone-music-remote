#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/remote-ble.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
sed '/^import CoreBluetooth$/d' mac/Radio.swift > "$work/Radio.swift"
swiftc -swift-version 5 -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-$work/modules}" \
  "$work/Radio.swift" mac/PlayerModel.swift tests/ble/{FakeBluetooth,main}.swift -o "$work/test"
"$work/test" slow & pid=$!
failed=0
"$work/test" paged || failed=1
wait "$pid" || failed=1
exit "$failed"
