#!/usr/bin/env bash
# Build a disposable test APK. The signing key lives only in the temporary directory.
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
: "${ANDROID_HOME:?Set ANDROID_HOME to a local SDK with platform 35 and build tools 35.0.0}"
bt=${BUILD_TOOLS:-"$ANDROID_HOME/build-tools/35.0.0"}
android="$ANDROID_HOME/platforms/android-35/android.jar"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/classes" "$tmp/dex"
compiler=(javac -source 8 -target 8)
if [[ -n ${ECJ_JAR:-} ]]; then compiler=(java -jar "$ECJ_JAR" -1.8); fi
"${compiler[@]}" -encoding UTF-8 -proc:none -classpath "$android" -d "$tmp/classes" "$src"/*.java
java -ea -cp "$tmp/classes" org.haotian.gnsscontrol.WindowTest
"$bt/aapt2" link -I "$android" --manifest "$src/AndroidManifest.xml" -o "$tmp/base.apk"
"$bt/d8" --min-api 31 --lib "$android" --output "$tmp/dex" "$tmp/classes/org/haotian/gnsscontrol"/{Probe*,Window}.class
(cd "$tmp/dex" && zip -q "$tmp/base.apk" classes.dex)
"$bt/zipalign" -f 4 "$tmp/base.apk" "$tmp/aligned.apk"
export GNSS_TEMP_PASS
GNSS_TEMP_PASS=$(openssl rand -hex 20)
keytool -genkeypair -alias test -keyalg RSA -keysize 3072 -validity 365 -dname "CN=Haotian GNSS local test" \
    -keystore "$tmp/test.p12" -storetype PKCS12 -storepass:env GNSS_TEMP_PASS
"$bt/apksigner" sign --ks "$tmp/test.p12" --ks-pass env:GNSS_TEMP_PASS --out "$tmp/probe.apk" "$tmp/aligned.apk"
"$bt/apksigner" verify --verbose "$tmp/probe.apk"
"$bt/aapt" dump permissions "$tmp/probe.apk"
cp "$tmp/probe.apk" "${1:-haotian-gnss-control.apk}"
