#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 17)}"
sdk="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
platform="${ANDROID_JAR:-$sdk/platforms/android-36/android.jar}"
work="$(mktemp -d "${TMPDIR:-/tmp}/remote-tests.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
"$JAVA_HOME/bin/javac" --release 8 -encoding UTF-8 -classpath "$platform" -d "$work" \
    src/{Policy,Heart}.java android/src/{MediaBridge,MusicListener,CatalogCheck}.java tests/*.java
for suite in HeartTest PolicyTest CoverSlicesTest CatalogTest; do
    "$JAVA_HOME/bin/java" -cp "$work:$platform" "local.netease.probe.$suite"
done
