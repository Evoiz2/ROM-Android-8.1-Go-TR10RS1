#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out/overlay_out}"
OVERLAY_SRC="$ROOT_DIR/system_mods/overlay/TR10RS1GoFrameworkOverlay"
WORK_DIR="$ROOT_DIR/work/overlay"

rm -rf "$WORK_DIR" "$OUT_DIR"
mkdir -p "$WORK_DIR" "$OUT_DIR"

# Locate android.jar, aapt, zipalign, apksigner on runner
ANDROID_JAR=""
for api in 27 28 29 30 33 34; do
  if [ -n "${ANDROID_HOME:-}" ] && [ -f "$ANDROID_HOME/platforms/android-$api/android.jar" ]; then
    ANDROID_JAR="$ANDROID_HOME/platforms/android-$api/android.jar"
    break
  fi
done
if [ -z "$ANDROID_JAR" ] && [ -n "${ANDROID_HOME:-}" ]; then
  ANDROID_JAR="$(find "$ANDROID_HOME/platforms" -name android.jar 2>/dev/null | sort | head -n1 || true)"
fi
[ -n "$ANDROID_JAR" ] || { echo "Error: android.jar not found under ANDROID_HOME" >&2; exit 1; }

BT_DIR=""
if [ -n "${ANDROID_HOME:-}" ] && [ -d "$ANDROID_HOME/build-tools" ]; then
  BT_DIR="$(ls -1d "$ANDROID_HOME/build-tools/"* 2>/dev/null | sort -V | tail -n1 || true)"
fi

AAPT="${BT_DIR:+$BT_DIR/aapt}"
ZIPALIGN="${BT_DIR:+$BT_DIR/zipalign}"
APKSIGNER="${BT_DIR:+$BT_DIR/apksigner}"
[ -x "$AAPT" ] || AAPT="$(command -v aapt)"
[ -x "$ZIPALIGN" ] || ZIPALIGN="$(command -v zipalign)"
[ -x "$APKSIGNER" ] || APKSIGNER="$(command -v apksigner)"

echo "Using android.jar=$ANDROID_JAR"
echo "Using aapt=$AAPT"

"$AAPT" package -f -M "$OVERLAY_SRC/AndroidManifest.xml" \
  -S "$OVERLAY_SRC/res" \
  -I "$ANDROID_JAR" \
  -F "$WORK_DIR/overlay_unaligned.apk"

"$ZIPALIGN" -f 4 "$WORK_DIR/overlay_unaligned.apk" "$WORK_DIR/overlay_aligned.apk"

# Generate ephemeral testkey if no keystore provided
KEYSTORE="$WORK_DIR/testkey.jks"
keytool -genkeypair -noprompt \
  -keystore "$KEYSTORE" -storepass android -keypass android \
  -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=TR10RS1, OU=Android, O=Canaima, C=VE" >/dev/null 2>&1

"$APKSIGNER" sign --v1-signing-enabled true --v2-signing-enabled true \
  --ks "$KEYSTORE" --ks-pass pass:android --ks-key-alias androiddebugkey \
  --out "$OUT_DIR/TR10RS1GoFrameworkOverlay.apk" "$WORK_DIR/overlay_aligned.apk"

ls -lh "$OUT_DIR/TR10RS1GoFrameworkOverlay.apk"
echo "OVERLAY_BUILD_OK"
