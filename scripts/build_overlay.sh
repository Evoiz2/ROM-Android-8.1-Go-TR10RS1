#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out/overlay_out}"
OVERLAY_SRC="$ROOT_DIR/system_mods/overlay/TR10RS1GoFrameworkOverlay"
WORK_DIR="$ROOT_DIR/work/overlay"
DL_DIR="${DL_DIR:-$ROOT_DIR/work/downloads}"
WEBVIEW_URL="${WEBVIEW_URL:-https://github.com/JonaNorman/WebViewPackage/releases/download/google/122.0.6261.64_min26_x86.apk}"

rm -rf "$WORK_DIR" "$OUT_DIR"
mkdir -p "$WORK_DIR/src" "$OUT_DIR" "$DL_DIR"
cp -a "$OVERLAY_SRC/." "$WORK_DIR/src/"

if [ ! -s "$DL_DIR/GoogleWebView_x86.apk" ]; then
  echo "Downloading official Google Android System WebView (x86, Android 8.0+)..."
  curl -fL --retry 3 -o "$DL_DIR/GoogleWebView_x86.apk" "$WEBVIEW_URL"
fi

WEBVIEW_SIG="$(python3 - "$DL_DIR/GoogleWebView_x86.apk" <<'PY'
import base64, re, struct, subprocess, sys, zipfile

apk_path = sys.argv[1]
data = open(apk_path, "rb").read()
cert_der = None

# Prefer APK Signature Scheme v2/v3 block (used by modern official Google WebView APKs)
eocd = data.rfind(b"PK\x05\x06")
if eocd != -1:
    cd_off = struct.unpack_from("<I", data, eocd + 16)[0]
    if cd_off >= 24 and data[cd_off - 16 : cd_off] == b"APK Sig Block 42":
        blk_sz = struct.unpack_from("<Q", data, cd_off - 24)[0]
        pos = cd_off - blk_sz
        end = cd_off - 24
        while pos + 12 <= end:
            plen = struct.unpack_from("<Q", data, pos)[0]
            pid = struct.unpack_from("<I", data, pos + 8)[0]
            val = data[pos + 12 : pos + 8 + plen]
            if pid in (0x7109871A, 0xF05368C0):
                sd_len = struct.unpack_from("<I", val, 8)[0]
                sd = val[12 : 12 + sd_len]
                dig_len = struct.unpack_from("<I", sd, 0)[0]
                certs_off = 4 + dig_len
                c1_len = struct.unpack_from("<I", sd, certs_off + 4)[0]
                cert_der = sd[certs_off + 8 : certs_off + 8 + c1_len]
                break
            pos += 8 + plen

# Fallback to v1 JAR signature (META-INF/*.RSA)
if cert_der is None:
    with zipfile.ZipFile(apk_path) as z:
        rsa = [n for n in z.namelist() if n.startswith("META-INF/") and n.endswith((".RSA", ".EC", ".DSA"))][0]
        p = subprocess.run(["openssl", "pkcs7", "-inform", "DER", "-print_certs"], input=z.read(rsa), capture_output=True, check=True)
    m = re.search(r"-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----", p.stdout.decode(), re.S)
    assert m, "Certificate block not found in WebView APK"
    cert_der = base64.b64decode("".join(m.group(1).split()))

assert cert_der and len(cert_der) > 100, "Failed to extract WebView signing certificate"
print(base64.b64encode(cert_der).decode())
PY
)"

mkdir -p "$WORK_DIR/src/res/xml"
cat > "$WORK_DIR/src/res/xml/config_webview_packages.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<webviewproviders>
    <webviewprovider description="Google WebView" packageName="com.google.android.webview" availableByDefault="true">
        <signature>$WEBVIEW_SIG</signature>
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
