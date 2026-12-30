#!/bin/bash
# Offline integration tests: use the real model, in-memory Radio and preferences.
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/suisheng-test.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc -swift-version 5 -parse-as-library \
  -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-$work/modules}" \
  mac/PlayerModel.swift tests/PlayerModelTest.swift -o "$work/test-model"
"$work/test-model"
