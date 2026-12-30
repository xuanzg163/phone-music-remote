#!/bin/bash
# Offline compilation using Android SDK Platform 36 and Build-Tools 36.
set -euo pipefail
cd "$(dirname "$0")"
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 17)}"
export PATH="$JAVA_HOME/bin:$PATH"
sdk="${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}"
platform="${ANDROID_JAR:-$sdk/platforms/android-36/android.jar}"
bt="${BUILD_TOOLS:-$sdk/build-tools/36.0.0}"
keys="${SUISHENG_KEYS:-$HOME/.android/suisheng-local}"
[[ -f "$platform" && -x "$bt/d8" ]] || { echo "找不到 Android 36 SDK 或 Build Tools"; exit 1; }
dir="$(mktemp -d "${TMPDIR:-/tmp}/suisheng-apk.XXXXXXXX")"
trap 'rm -rf -- "$dir"' EXIT
mkdir -p "$dir"/{gen,dex,classes}
"$bt/aapt2" compile --dir res -o "$dir/res.zip"
"$bt/aapt2" link -I "$platform" --manifest AndroidManifest.xml --java "$dir/gen" "$dir/res.zip" -o "$dir/raw.apk"
javac -encoding UTF-8 --release 8 -classpath "$platform" -d "$dir/classes" "$dir/gen/local/netease/probe/R.java" ../src/{Policy,Heart}.java src/*.java
jar cf "$dir/classes.jar" -C "$dir/classes" .
"$bt/d8" --min-api 31 --lib "$platform" --output "$dir/dex" "$dir/classes.jar"
(cd "$dir/dex" && zip -q -9 "$dir/raw.apk" classes.dex)
"$bt/zipalign" -f -P 16 4 "$dir/raw.apk" "$dir/aligned.apk"
(
 umask 077
 if [[ ! -e "$keys" ]]; then
   mkdir -p "$keys"
   openssl rand -hex 32 > "$keys/pass"
   keytool -genkeypair -keystore "$keys/local.p12" -alias suisheng -storetype PKCS12 -keyalg RSA -keysize 3072 -validity 10000 -dname "CN=Suisheng Local" -storepass:file "$keys/pass"
 fi
 test -f "$keys/local.p12" && test -f "$keys/pass"
 "$bt/apksigner" sign --ks "$keys/local.p12" --ks-key-alias suisheng --ks-pass "file:$keys/pass" --v4-signing-enabled false --out "$dir/手机音乐遥控器.apk" "$dir/aligned.apk"
)
"$bt/apksigner" verify --verbose "$dir/手机音乐遥控器.apk"
"$bt/aapt2" dump permissions "$dir/手机音乐遥控器.apk"
cp "$dir/手机音乐遥控器.apk" 手机音乐遥控器.apk
chmod 644 手机音乐遥控器.apk
ls -lh 手机音乐遥控器.apk
