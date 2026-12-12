#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out/overlay_out}"
OVERLAY_SRC="$ROOT_DIR/system_mods/overlay/TR10RS1GoFrameworkOverlay"
WORK_DIR="$ROOT_DIR/work/overlay"
DL_DIR="${DL_DIR:-$ROOT_DIR/work/downloads}"
BROMITE_URL="${BROMITE_URL:-https://github.com/bromite/bromite/releases/download/108.0.5359.156/x86_SystemWebView.apk}"

rm -rf "$WORK_DIR" "$OUT_DIR"
mkdir -p "$WORK_DIR/src" "$OUT_DIR" "$DL_DIR"
cp -a "$OVERLAY_SRC/." "$WORK_DIR/src/"

if [ ! -s "$DL_DIR/x86_SystemWebView.apk" ]; then
  echo "Downloading Bromite x86 SystemWebView..."
  curl -fL --retry 3 -o "$DL_DIR/x86_SystemWebView.apk" "$BROMITE_URL"
fi

BROMITE_SIG="$(python3 - "$DL_DIR/x86_SystemWebView.apk" <<'PY'
import base64, re, subprocess, sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    rsa = [n for n in z.namelist() if n.startswith("META-INF/") and n.endswith((".RSA", ".EC", ".DSA"))][0]
    p = subprocess.run(["openssl", "pkcs7", "-inform", "DER", "-print_certs"], input=z.read(rsa), capture_output=True, check=True)
m = re.search(r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----", p.stdout.decode(), re.S)
assert m, "Certificate block not found in Bromite APK"
b64 = "".join(m.group(1).split())
print(base64.b64encode(base64.b64decode(b64)).decode())
PY
)"

mkdir -p "$WORK_DIR/src/res/xml"
cat > "$WORK_DIR/src/res/xml/config_webview_packages.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<webviewproviders>
    <webviewprovider description="Bromite WebView" packageName="org.bromite.webview" availableByDefault="true">
        <signature>$BROMITE_SIG</signature>
    </webviewprovider>
    <webviewprovider description="Android WebView" packageName="com.android.webview" availableByDefault="true">
    </webviewprovider>
</webviewproviders>
EOF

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

"$AAPT" package -f -M "$WORK_DIR/src/AndroidManifest.xml" \
  -S "$WORK_DIR/src/res" \
  -I "$ANDROID_JAR" \
  -F "$WORK_DIR/overlay_unaligned.apk"

"$ZIPALIGN" -f 4 "$WORK_DIR/overlay_unaligned.apk" "$WORK_DIR/overlay_aligned.apk"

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
