#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$ROOT_DIR/work/rom"
KERNEL_OUT="${KERNEL_OUT:-$ROOT_DIR/out/kernel_out}"
OVERLAY_OUT="${OVERLAY_OUT:-$ROOT_DIR/out/overlay_out}"
RELEASE_DIR="$ROOT_DIR/out/ROM_ANDROID_8.1_GO_TR10RS1"
ISO_URL="${ISO_URL:-https://sourceforge.net/projects/android-x86/files/Release%208.1/android-x86-8.1-r6.iso/download}"
BASE_ZIP_URL="${BASE_ZIP_URL:-https://github.com/PotatoCharge/ROM-Android-6.0-TR10RS1/releases/download/v1.1/ROM.ANDROID.6.0.TR10RS1.zip}"
WEBVIEW_URL="${WEBVIEW_URL:-https://github.com/JonaNorman/WebViewPackage/releases/download/google/122.0.6261.64_min26_x86.apk}"
AURORA_URL="${AURORA_URL:-https://f-droid.org/repo/com.aurora.store_77.apk}"
VIA_URL="${VIA_URL:-https://res.viayoo.com/v1/via-release.apk}"
VIA_FALLBACK_URL="${VIA_FALLBACK_URL:-https://web.archive.org/web/2026id_/https://res.viayoo.com/v1/via-release.apk}"
NEWPIPE_URL="${NEWPIPE_URL:-https://github.com/TeamNewPipe/NewPipe/releases/download/v0.29.3/NewPipe_v0.29.3.apk}"
LAUNCHER3GO_URL="${LAUNCHER3GO_URL:-https://github.com/amirzaidi/Launcher3/releases/download/Pixel-v3.9.1/Launcher3-l3go-release.apk}"
MICROG_GMS_URL="${MICROG_GMS_URL:-https://github.com/microg/GmsCore/releases/download/v0.3.18.252432/com.google.android.gms-252432036.apk}"
MICROG_COMPANION_URL="${MICROG_COMPANION_URL:-https://github.com/microg/GmsCore/releases/download/v0.3.18.252432/com.android.vending-84022636.apk}"
MICROG_GSF_URL="${MICROG_GSF_URL:-https://github.com/microg/GsfProxy/releases/download/v0.1.0/GsfProxy.apk}"

rm -rf "$WORK_DIR" "$RELEASE_DIR"
mkdir -p "$WORK_DIR/iso" "$WORK_DIR/mnt_sys" "$WORK_DIR/ramdisk" "$RELEASE_DIR"

echo "[1/7] Checking kernel & overlay artifacts..."
test -s "$KERNEL_OUT/bzImage"
test -s "$KERNEL_OUT/acpi_override.cpio"
test -s "$OVERLAY_OUT/TR10RS1GoFrameworkOverlay.apk"

echo "[2/7] Downloading Android-x86 8.1-r6 ISO, TR10RS1 base images, WebView & FOSS stores..."
DL_DIR="${DL_DIR:-$ROOT_DIR/work/downloads}"
mkdir -p "$DL_DIR"
if [ ! -s "$DL_DIR/android-x86-8.1-r6.iso" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/android-x86-8.1-r6.iso" "$ISO_URL"
fi
if [ ! -s "$DL_DIR/base60.zip" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/base60.zip" "$BASE_ZIP_URL"
fi
if [ ! -s "$DL_DIR/GoogleWebView_x86.apk" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/GoogleWebView_x86.apk" "$WEBVIEW_URL"
fi
if [ ! -s "$DL_DIR/AuroraStore.apk" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/AuroraStore.apk" "$AURORA_URL"
fi
if [ ! -s "$DL_DIR/ViaBrowser.apk" ]; then
  curl -fL --retry 3 --retry-delay 3 --retry-all-errors --connect-timeout 15 --max-time 60 -A "Mozilla/5.0" -o "$DL_DIR/ViaBrowser.apk" "$VIA_URL" \
    || curl -fL --retry 5 --retry-delay 5 --retry-all-errors --connect-timeout 20 --max-time 180 -A "Mozilla/5.0" -o "$DL_DIR/ViaBrowser.apk" "$VIA_FALLBACK_URL"
  unzip -tq "$DL_DIR/ViaBrowser.apk" >/dev/null
fi
if [ ! -s "$DL_DIR/NewPipe.apk" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/NewPipe.apk" "$NEWPIPE_URL"
fi
if [ ! -s "$DL_DIR/Launcher3Go.apk" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/Launcher3Go.apk" "$LAUNCHER3GO_URL"
  unzip -tq "$DL_DIR/Launcher3Go.apk" >/dev/null
fi
if [ ! -s "$DL_DIR/GmsCore.apk" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/GmsCore.apk" "$MICROG_GMS_URL"
fi
if [ ! -s "$DL_DIR/Phonesky.apk" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/Phonesky.apk" "$MICROG_COMPANION_URL"
fi
if [ ! -s "$DL_DIR/GsfProxy.apk" ]; then
  curl -fL --retry 5 --retry-delay 3 --retry-all-errors -o "$DL_DIR/GsfProxy.apk" "$MICROG_GSF_URL"
fi

echo "[3/7] Extracting Android-x86 8.1-r6 system.img & ramdisk.img..."
7z x -y -o"$WORK_DIR/iso" "$DL_DIR/android-x86-8.1-r6.iso" ramdisk.img initrd.img system.sfs >/dev/null
test -s "$WORK_DIR/iso/initrd.img" || { echo "Error: initrd.img missing from ISO" >&2; exit 1; }
echo "=== android-x86 initrd /init (first stage) key lines ==="
( cd "$WORK_DIR" && mkdir -p initrd_peek && cd initrd_peek && zcat "$WORK_DIR/iso/initrd.img" | cpio -id init 2>/dev/null && grep -nE "build.prop|RAMDISK|ROOT:-|check_root|switch_root" init ) || true
unsquashfs -d "$WORK_DIR/sfs" "$WORK_DIR/iso/system.sfs" >/dev/null
mv "$WORK_DIR/sfs/system.img" "$WORK_DIR/system_raw.img"
rm -f "$WORK_DIR/iso/system.sfs" "$DL_DIR/android-x86-8.1-r6.iso"

echo "[4/7] Extracting TR10RS1 esp.img, fastboot.img, recovery.img, config.img..."
unzip -q -j "$DL_DIR/base60.zip" \
  "ROM ANDROID 6.0 TR10RS1 SINGAPPS/esp.img" \
  "ROM ANDROID 6.0 TR10RS1 SINGAPPS/fastboot.img" \
  "ROM ANDROID 6.0 TR10RS1 SINGAPPS/recovery.img" \
  "ROM ANDROID 6.0 TR10RS1 SINGAPPS/config.img" \
  -d "$RELEASE_DIR"
rm -f "$DL_DIR/base60.zip"

echo "[5/7] Customizing system.img for Android 8.1 Go (TR10RS1, sin GApps)..."
sudo mount -o loop,rw "$WORK_DIR/system_raw.img" "$WORK_DIR/mnt_sys"

SYS_PREFIX="$WORK_DIR/mnt_sys/system"
if ! sudo test -f "$SYS_PREFIX/build.prop" && sudo test -f "$WORK_DIR/mnt_sys/build.prop"; then
  SYS_PREFIX="$WORK_DIR/mnt_sys"
fi
sudo test -f "$SYS_PREFIX/build.prop" || { echo "Error: build.prop not found in system.img" >&2; exit 1; }

# Debloat Google Apps, telephony, telemetry, and heavy apps
while IFS= read -r line; do
  pkg="$(printf '%s' "$line" | sed 's/#.*//' | xargs)"
  [ -z "$pkg" ] && continue
  sudo rm -rf "$SYS_PREFIX/app/$pkg" "$SYS_PREFIX/priv-app/$pkg"
done < "$ROOT_DIR/system_mods/debloat_list.txt"

# Guaranteed removal by AndroidManifest package name (catches Terminal/DevTools/Calibration/Browser regardless of folder name)
sudo python3 - "$SYS_PREFIX" <<'PY'
import glob, os, shutil, sys, zipfile

sys_prefix = sys.argv[1]
ban_pkgs = [
    "jackpal.androidterm",
    "com.android.terminal",
    "com.android.development",
    "org.zeroxlab.util.tscal",
    "com.android.browser",
    "org.lineageos.jelly",
]
ban_needles = []
for p in ban_pkgs:
    ban_needles.append((p, p.encode("utf-8"), p.encode("utf-16le")))

for base in ("app", "priv-app"):
    root = os.path.join(sys_prefix, base)
    if not os.path.isdir(root):
        continue
    for entry in sorted(os.listdir(root)):
        full = os.path.join(root, entry)
        apks = [full] if full.endswith(".apk") and os.path.isfile(full) else glob.glob(os.path.join(full, "*.apk"))
        removed = False
        for apk in apks:
            try:
                with zipfile.ZipFile(apk) as z:
                    if "AndroidManifest.xml" not in z.namelist():
                        continue
                    m = z.read("AndroidManifest.xml")
            except Exception:
                continue
            for pname, u8, u16 in ban_needles:
                if u8 in m or u16 in m:
                    print(f"Debloat manifest-match: removing {base}/{entry} ({pname})")
                    if os.path.isdir(full):
                        shutil.rmtree(full)
                    else:
                        os.remove(full)
                    removed = True
                    break
            if removed:
                break
PY

# Verify zero GMS / Google bloat remains
for g in GmsCore Phonesky GoogleServicesFramework GoogleLoginService SetupWizard Velvet Chrome WebViewGoogle; do
  if sudo test -d "$SYS_PREFIX/app/$g" || sudo test -d "$SYS_PREFIX/priv-app/$g"; then
    echo "Error: Google package $g was not removed!" >&2
    exit 1
  fi
done

# Install official Google Android System WebView (x86, Android 8.0+), Aurora Store, Via Browser, NewPipe, Launcher3 Go & microG (3 modules)
sudo mkdir -p "$SYS_PREFIX/app/webview" "$SYS_PREFIX/app/AuroraStore" \
              "$SYS_PREFIX/app/ViaBrowser" "$SYS_PREFIX/app/NewPipe" "$SYS_PREFIX/app/Launcher3Go" \
              "$SYS_PREFIX/priv-app/GmsCore" "$SYS_PREFIX/priv-app/Phonesky" "$SYS_PREFIX/priv-app/GsfProxy" \
              "$SYS_PREFIX/etc/permissions" "$SYS_PREFIX/etc/sysconfig"
sudo cp "$DL_DIR/GoogleWebView_x86.apk" "$SYS_PREFIX/app/webview/webview.apk"
sudo cp "$DL_DIR/AuroraStore.apk" "$SYS_PREFIX/app/AuroraStore/AuroraStore.apk"
sudo cp "$DL_DIR/ViaBrowser.apk" "$SYS_PREFIX/app/ViaBrowser/ViaBrowser.apk"
sudo cp "$DL_DIR/NewPipe.apk" "$SYS_PREFIX/app/NewPipe/NewPipe.apk"
sudo cp "$DL_DIR/Launcher3Go.apk" "$SYS_PREFIX/app/Launcher3Go/Launcher3Go.apk"
sudo cp "$DL_DIR/GmsCore.apk" "$SYS_PREFIX/priv-app/GmsCore/GmsCore.apk"
sudo cp "$DL_DIR/Phonesky.apk" "$SYS_PREFIX/priv-app/Phonesky/Phonesky.apk"
sudo cp "$DL_DIR/GsfProxy.apk" "$SYS_PREFIX/priv-app/GsfProxy/GsfProxy.apk"
sudo cp "$ROOT_DIR/system_mods/etc/permissions/privapp-permissions-microg.xml" "$SYS_PREFIX/etc/permissions/privapp-permissions-microg.xml"
sudo cp "$ROOT_DIR/system_mods/etc/sysconfig/microg.xml" "$SYS_PREFIX/etc/sysconfig/microg.xml"
sudo chmod 0755 "$SYS_PREFIX/app/webview" "$SYS_PREFIX/app/AuroraStore" \
                "$SYS_PREFIX/app/ViaBrowser" "$SYS_PREFIX/app/NewPipe" "$SYS_PREFIX/app/Launcher3Go" \
                "$SYS_PREFIX/priv-app/GmsCore" "$SYS_PREFIX/priv-app/Phonesky" "$SYS_PREFIX/priv-app/GsfProxy"
sudo chmod 0644 "$SYS_PREFIX/app/webview/webview.apk" "$SYS_PREFIX/app/AuroraStore/AuroraStore.apk" \
                "$SYS_PREFIX/app/ViaBrowser/ViaBrowser.apk" "$SYS_PREFIX/app/NewPipe/NewPipe.apk" \
                "$SYS_PREFIX/app/Launcher3Go/Launcher3Go.apk" \
                "$SYS_PREFIX/priv-app/GmsCore/GmsCore.apk" "$SYS_PREFIX/priv-app/Phonesky/Phonesky.apk" "$SYS_PREFIX/priv-app/GsfProxy/GsfProxy.apk" \
                "$SYS_PREFIX/etc/permissions/privapp-permissions-microg.xml" "$SYS_PREFIX/etc/sysconfig/microg.xml"

# Merge build.prop cleanly (override existing keys, append new ones)
sudo python3 - "$SYS_PREFIX/build.prop" "$ROOT_DIR/system_mods/build_go_append.prop" "$WORK_DIR/build.prop.new" <<'PY'
import sys
orig_path, add_path, out_path = sys.argv[1:4]
overrides = {}
order_add = []
with open(add_path, "r", encoding="utf-8") as f:
    for line in f:
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        if k not in overrides:
            order_add.append(k)
        overrides[k] = v

seen = set()
out_lines = []
with open(orig_path, "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        s = line.rstrip("\n")
        if s and not s.startswith("#") and "=" in s:
            k, _ = s.split("=", 1)
            if k in overrides:
                out_lines.append(f"{k}={overrides[k]}")
                seen.add(k)
                continue
        out_lines.append(s)

out_lines.append("")
out_lines.append("# --- TR10RS1 Android 8.1 Go additions ---")
for k in order_add:
    if k not in seen:
        out_lines.append(f"{k}={overrides[k]}")

with open(out_path, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(out_lines) + "\n")
PY
sudo cp "$WORK_DIR/build.prop.new" "$SYS_PREFIX/build.prop"
sudo chmod 0644 "$SYS_PREFIX/build.prop"

# Install RRO overlay, vendor hardware init/configs, Goodix GT9271 firmware/IDC, and 4.19 kernel modules
sudo mkdir -p "$SYS_PREFIX/vendor/overlay" "$SYS_PREFIX/vendor/etc" "$SYS_PREFIX/vendor/firmware" \
              "$SYS_PREFIX/lib/firmware" "$SYS_PREFIX/etc/firmware" "$SYS_PREFIX/usr/idc" "$SYS_PREFIX/lib/modules"
sudo cp "$OVERLAY_OUT/TR10RS1GoFrameworkOverlay.apk" "$SYS_PREFIX/vendor/overlay/TR10RS1GoFrameworkOverlay.apk"
sudo chmod 0644 "$SYS_PREFIX/vendor/overlay/TR10RS1GoFrameworkOverlay.apk"

sudo cp "$ROOT_DIR/system_mods/vendor/etc/init.sh" "$SYS_PREFIX/vendor/etc/init.sh"
sudo cp "$ROOT_DIR/system_mods/vendor/etc/mixer_paths.xml" "$SYS_PREFIX/vendor/etc/mixer_paths.xml"
sudo cp "$ROOT_DIR/system_mods/vendor/etc/mixer_paths.xml" "$SYS_PREFIX/etc/mixer_paths.xml"
sudo cp "$ROOT_DIR/system_mods/vendor/etc/fg_config_xpwr.bin" "$SYS_PREFIX/vendor/etc/fg_config_xpwr.bin"
sudo chmod 0755 "$SYS_PREFIX/vendor/etc/init.sh"
sudo chmod 0644 "$SYS_PREFIX/vendor/etc/mixer_paths.xml" "$SYS_PREFIX/etc/mixer_paths.xml" "$SYS_PREFIX/vendor/etc/fg_config_xpwr.bin"

# Fix Intel Bay Trail SST audio XRUN death-loop (slow-motion video + garbled speaker audio):
# Bay Trail sst-mfld-platform rounds period_size 512 -> 528 (11ms, multiple of 48 frames), so
# 2 HW periods = 1056 frames > audio.primary.x86.so default start_threshold=1024. After any XRUN,
# writing 1 AudioFlinger chunk (1024 frames) starts DMA immediately and SST advances hw_ptr to
# 1056 > 1024 -> repeating -EPIPE every 184ms. Raising start_threshold to 2048 (2 chunks = 42.7ms)
# ensures 2048 > 1056 frames are queued before DMA trigger.
sudo python3 - "$SYS_PREFIX/lib/hw/audio.primary.x86.so" <<'PY'
import os, struct, sys

so_path = sys.argv[1]
assert os.path.isfile(so_path), f"audio HAL not found: {so_path}"
data = bytearray(open(so_path, "rb").read())
old = struct.pack("<10I", 2, 48000, 512, 8, 0, 1024, 0, 0, 0, 0)
new = struct.pack("<10I", 2, 48000, 512, 8, 0, 2048, 0, 0, 0, 0)
cnt = data.count(old)
assert cnt == 1, f"Expected 1 pcm_config match in {so_path}, found {cnt}"
off = data.index(old)
data[off : off + len(old)] = new
open(so_path, "wb").write(data)
os.chmod(so_path, 0o644)
print(f"Patched audio.primary.x86.so pcm_config start_threshold 1024 -> 2048 (offset {hex(off)})")
PY

# Goodix GT9271 firmware config, factory RTL8723BS BT fw+config (from TR10RS1 4.4.4/6.0), & IDC touch profiles
sudo mkdir -p "$SYS_PREFIX/lib/firmware/rtl_bt" "$SYS_PREFIX/etc/firmware/rtl_bt" "$SYS_PREFIX/vendor/firmware/rtl_bt"
for fw_dir in "$SYS_PREFIX/lib/firmware/rtl_bt" "$SYS_PREFIX/etc/firmware/rtl_bt" "$SYS_PREFIX/vendor/firmware/rtl_bt"; do
  sudo cp "$ROOT_DIR/system_mods/firmware/rtl_bt/rtl8723bs_fw.bin" "$fw_dir/rtl8723bs_fw.bin"
  sudo cp "$ROOT_DIR/system_mods/firmware/rtl_bt/rtl8723bs_config-OBDA8723.bin" "$fw_dir/rtl8723bs_config-OBDA8723.bin"
  sudo chmod 0644 "$fw_dir/rtl8723bs_fw.bin" "$fw_dir/rtl8723bs_config-OBDA8723.bin"
done
# Remove powerbtnd binary so Android Power Button (duplicate KEY_POWER on LNXPWRBN) never spawns
sudo rm -f "$SYS_PREFIX/bin/powerbtnd" "$SYS_PREFIX/vendor/bin/powerbtnd" "$SYS_PREFIX/etc/init/powerbtnd.rc" "$SYS_PREFIX/vendor/etc/init/powerbtnd.rc"
# Disable daemons for nonexistent TR10RS1 hardware (no cellular modem, no GPS chip, no cable TV CAS, stub thermalserviced)
sudo rm -f \
  "$SYS_PREFIX/vendor/etc/init/rild.rc" \
  "$SYS_PREFIX/vendor/etc/init/android.hardware.gnss@1.0-service.rc" \
  "$SYS_PREFIX/vendor/etc/init/android.hardware.cas@1.0-service.rc" \
  "$SYS_PREFIX/etc/init/thermalservice.rc"
# Cleanly drop gnss & cas HAL entries from vendor/manifest.xml so hwservicemanager never waits on them
sudo python3 - "$SYS_PREFIX/vendor/manifest.xml" <<'PY'
import os, re, sys
p = sys.argv[1]
if os.path.isfile(p):
    s = open(p, "r", encoding="utf-8").read()
    new_s = re.sub(
        r"\s*<hal\b[^>]*>\s*<name>android\.hardware\.(?:gnss|cas)</name>.*?</hal>",
        "",
        s,
        flags=re.S,
    )
    if new_s != s:
        open(p, "w", encoding="utf-8", newline="\n").write(new_s)
        os.chmod(p, 0o644)
        print(f"Removed unused gnss/cas HAL entries from {p}")
PY
# Remove android-x86 freeform/floating-window feature permission so Recents stays clean
sudo rm -f "$SYS_PREFIX/etc/permissions/android.software.freeform_window_management.xml"
# Advertise Android USB Host API capability (for Micro-USB wired keyboards & OTG peripherals)
sudo mkdir -p "$SYS_PREFIX/etc/permissions"
cat <<'XML' | sudo tee "$SYS_PREFIX/etc/permissions/android.hardware.usb.host.xml" >/dev/null
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <feature name="android.hardware.usb.host" />
</permissions>
XML
sudo chmod 0644 "$SYS_PREFIX/etc/permissions/android.hardware.usb.host.xml"

# Fix front camera (cameraId="1", gc0310 max 640x480) media_profiles.xml:
# Removing bogus 1280x720 profiles prevents cameraserver/mediaserver crash & hang on Stop recording,
# and upgrading AAC audio from 8kHz/12.2kbps -> 44.1kHz/96kbps fixes muffled telephone-quality video audio.
sudo python3 - "$SYS_PREFIX/etc/media_profiles.xml" "$SYS_PREFIX/vendor/etc/media_profiles.xml" "$SYS_PREFIX/vendor/etc/media_profiles_V1_0.xml" <<'PY'
import os, re, sys, xml.etree.ElementTree as ET

for mp in sys.argv[1:]:
    if not os.path.isfile(mp) or os.path.islink(mp):
        continue
    src = open(mp, "r", encoding="utf-8", errors="replace").read()
    if '<CamcorderProfiles cameraId="1">' not in src:
        continue
    idx1 = src.index('<CamcorderProfiles cameraId="1">')
    idx_end1 = src.index('</CamcorderProfiles>', idx1) + len('</CamcorderProfiles>')
    part0, part1, part2 = src[:idx1], src[idx1:idx_end1], src[idx_end1:]

    def upgrade_aac(chunk):
        return re.sub(
            r'<Audio\s+codec="aac"\s+bitRate="12200"\s+sampleRate="8000"\s+channels="1"\s*/>',
            '<Audio codec="aac"\n                   bitRate="96000"\n                   sampleRate="44100"\n                   channels="1" />',
            chunk,
        )

    part0 = upgrade_aac(part0)
    part1 = upgrade_aac(part1)
    part1 = re.sub(r'\s*<EncoderProfile\s+quality="(?:720p|1080p|timelapse720p|timelapse1080p)"[^>]*>.*?</EncoderProfile>', '', part1, flags=re.S)
    part1 = re.sub(
        r'(<Video\s+codec="h264"\s+bitRate=")\d+("\s+width=")(?:1280|1920)("\s+height=")(?:720|1080)(")',
        r'\g<1>1500000\g<2>640\g<3>480\g<4>',
        part1,
    )
    part1 = re.sub(
        r'(<Video\s+codec="h264"\s+bitRate=")3000000("\s+width="640"\s+height="480")',
        r'\g<1>1500000\g<2>',
        part1,
    )
    out = part0 + part1 + part2
    ET.fromstring(out)
    open(mp, "w", encoding="utf-8", newline="\n").write(out)
    os.chmod(mp, 0o644)
    print(f"Patched {mp} (cameraId=1 max=640x480, AAC=44.1kHz/96kbps)")
PY
sudo cp "$ROOT_DIR/system_mods/firmware/goodix_9271_cfg.bin" "$SYS_PREFIX/lib/firmware/goodix_9271_cfg.bin"
sudo cp "$ROOT_DIR/system_mods/firmware/goodix_9271_cfg.bin" "$SYS_PREFIX/etc/firmware/goodix_9271_cfg.bin"
sudo cp "$ROOT_DIR/system_mods/firmware/goodix_9271_cfg.bin" "$SYS_PREFIX/vendor/firmware/goodix_9271_cfg.bin"
sudo chmod 0644 "$SYS_PREFIX/lib/firmware/goodix_9271_cfg.bin" "$SYS_PREFIX/etc/firmware/goodix_9271_cfg.bin" "$SYS_PREFIX/vendor/firmware/goodix_9271_cfg.bin"
sudo cp "$ROOT_DIR/system_mods/usr/idc/"*.idc "$SYS_PREFIX/usr/idc/"
sudo chmod 0644 "$SYS_PREFIX/usr/idc/"*.idc

# Patch services.jar:
# 1) Unquicken services.vdex via vdexExtractor into a standard DEX
# 2) NOP DisplayManagerService.requestGlobalDisplayStateInternal STATE_OFF skip (6832 0007 -> 0000 0000)
# 3) Apply native microG Signature Spoofing (Lanchon/haystack sigspoof-hook-7.0-9.0 + sigspoof-core via DexPatcher)
# 4) Repack all classes*.dex into services.jar and remove stale oat/x86/services.{odex,vdex,art}
echo "Unquickening services.vdex with vdexExtractor, patching DisplayManagerService STATE_OFF & microG sigspoof..."
rm -rf "$WORK_DIR/vdexExtractor" "$WORK_DIR/vdex_out" "$WORK_DIR/haystack" "$WORK_DIR/services_dex_out"
git clone --depth=1 https://github.com/anestisb/vdexExtractor.git "$WORK_DIR/vdexExtractor"
mkdir -p "$WORK_DIR/vdexExtractor/bin" "$WORK_DIR/vdex_out" "$WORK_DIR/services_dex_out"
sed -i 's/-Werror//g' "$WORK_DIR/vdexExtractor/src/Makefile"
make -C "$WORK_DIR/vdexExtractor/src"
"$WORK_DIR/vdexExtractor/bin/vdexExtractor" \
  -i "$SYS_PREFIX/framework/oat/x86/services.vdex" \
  -o "$WORK_DIR/vdex_out" \
  --ignore-crc-error -f
ls -lh "$WORK_DIR/vdex_out/"

python3 - "$WORK_DIR/vdex_out/services_classes.dex" <<'PY'
import hashlib, os, struct, sys, zlib

dex_path = sys.argv[1]
assert os.path.isfile(dex_path), f"Unquickened DEX not found: {dex_path}"
dex = bytearray(open(dex_path, "rb").read())
assert dex[:4] == b"dex\n", f"Invalid DEX magic in {dex_path}"

needle = struct.pack("<6H", 0x7859, 0x2f11, 0x7959, 0x2f10, 0x6832, 0x0007)
repl   = struct.pack("<6H", 0x7859, 0x2f11, 0x7959, 0x2f10, 0x0000, 0x0000)
cnt = dex.count(needle)
assert cnt == 1, f"Expected 1 DisplayManagerService STATE_OFF skip match, found {cnt}"
pos = dex.index(needle)
dex[pos : pos + len(needle)] = repl

dex[12:32] = hashlib.sha1(dex[32:]).digest()
dex[8:12] = struct.pack("<I", zlib.adler32(dex[12:]) & 0xFFFFFFFF)
open(dex_path, "wb").write(dex)
print(f"Patched DisplayManagerService STATE_OFF in services_classes.dex (offset {hex(pos)}, size {len(dex)})")
PY

git clone --depth=1 https://github.com/Lanchon/haystack.git "$WORK_DIR/haystack"
java -jar "$WORK_DIR/haystack/tools/dexpatcher/dexpatcher-1.6.2.jar" \
  --api-level 27 --multi-dex --verbose \
  --output "$WORK_DIR/services_dex_out" \
  "$WORK_DIR/vdex_out/services_classes.dex" \
  "$WORK_DIR/haystack/patches/sigspoof-hook-7.0-9.0/services.jar.dex" \
  "$WORK_DIR/haystack/patches/sigspoof-core/services.jar.dex"
ls -lh "$WORK_DIR/services_dex_out/"

sudo python3 - "$WORK_DIR/services_dex_out" "$SYS_PREFIX/framework/oat/x86/services.vdex" "$SYS_PREFIX/framework/services.jar" <<'PY'
import glob, os, struct, sys, zipfile

dex_dir, vdex_path, jar_path = sys.argv[1:4]
dex_files = sorted(glob.glob(os.path.join(dex_dir, "classes*.dex")))
assert dex_files, f"No classes*.dex produced in {dex_dir}"

needle = struct.pack("<6H", 0x7859, 0x2f11, 0x7959, 0x2f10, 0x6832, 0x0007)
found_hook = False
for df in dex_files:
    raw = open(df, "rb").read()
    assert raw[:4] == b"dex\n", f"Invalid DEX output: {df}"
    assert raw.count(needle) == 0, f"STATE_OFF skip unexpectedly reappeared in {df}"
    if b"GeneratePackageInfoHook" in raw and b"FAKE_PACKAGE_SIGNATURE" in raw:
        found_hook = True
assert found_hook, "microG GeneratePackageInfoHook / FAKE_PACKAGE_SIGNATURE not found in patched services.jar DEX!"

tmp_jar = jar_path + ".new"
with zipfile.ZipFile(jar_path, "r") as zin, zipfile.ZipFile(tmp_jar, "w", compression=zipfile.ZIP_DEFLATED) as zout:
    for item in zin.infolist():
        if item.filename.startswith("classes") and item.filename.endswith(".dex"):
            continue
        zout.writestr(item, zin.read(item.filename))
    for df in dex_files:
        zout.writestr(os.path.basename(df), open(df, "rb").read())

os.replace(tmp_jar, jar_path)
os.chmod(jar_path, 0o644)
for stale in (
    vdex_path,
    vdex_path.replace(".vdex", ".odex"),
    vdex_path.replace(".vdex", ".art"),
):
    if os.path.exists(stale):
        os.remove(stale)
print(f"Repacked services.jar with {[os.path.basename(f) for f in dex_files]} (STATE_OFF + microG sigspoof verified)")
PY
rm -rf "$WORK_DIR/vdexExtractor" "$WORK_DIR/vdex_out" "$WORK_DIR/haystack" "$WORK_DIR/services_dex_out"

sudo rm -rf "$KERNEL_OUT/modules/lib/modules/"*/build "$KERNEL_OUT/modules/lib/modules/"*/source
find "$KERNEL_OUT/modules/lib/modules" -name "*.ko" -exec strip --strip-unneeded {} + 2>/dev/null || true
sudo rm -rf "$SYS_PREFIX/lib/modules/"4.19* "$SYS_PREFIX/lib/modules/"6.6*
sudo cp -a "$KERNEL_OUT/modules/lib/modules/"* "$SYS_PREFIX/lib/modules/"

# Install official Intel AtomISP ISP2400B0 firmware (irci_stable_candrpv_0415_20150423_1753) for Kernel 6.6 atomisp
echo "Installing Intel AtomISP ISP2400B0 firmware (shisp_2400b0_v21.bin)..."
ISP_FW_SHA256="3847b95fb9f1f8352c595ba7394d55b33176751372baae17f89aa483ec02a21b"
ISP_FW_TMP="$WORK_DIR/shisp_2400b0_v21.bin"
rm -f "$ISP_FW_TMP"
curl -fL --retry 5 --retry-delay 3 --retry-all-errors \
  "https://gitlab.com/kernel-firmware/linux-firmware/-/raw/main/intel/ipu/shisp_2400b0_v21.bin" \
  -o "$ISP_FW_TMP" || \
curl -fL --retry 5 --retry-delay 3 --retry-all-errors \
  "https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/intel/ipu/shisp_2400b0_v21.bin" \
  -o "$ISP_FW_TMP"
echo "${ISP_FW_SHA256}  ${ISP_FW_TMP}" | sha256sum -c -
sudo mkdir -p "$SYS_PREFIX/lib/firmware/intel/ipu" "$SYS_PREFIX/etc/firmware"
sudo cp "$ISP_FW_TMP" "$SYS_PREFIX/lib/firmware/shisp_2400b0_v21.bin"
sudo chmod 0644 "$SYS_PREFIX/lib/firmware/shisp_2400b0_v21.bin"
sudo ln -sf /system/lib/firmware/shisp_2400b0_v21.bin "$SYS_PREFIX/etc/firmware/shisp_2400b0_v21.bin"
sudo ln -sf /system/lib/firmware/shisp_2400b0_v21.bin "$SYS_PREFIX/lib/firmware/intel/ipu/shisp_2400b0_v21.bin"
rm -f "$ISP_FW_TMP"
ls -lh "$SYS_PREFIX/lib/firmware/shisp_2400b0_v21.bin" "$SYS_PREFIX/etc/firmware/shisp_2400b0_v21.bin"

# Safe size trim: remove unused firmware (not present on TR10RS1), ART debug libs, and i915_dri.so (~170 MB saved)
echo "Trimming unused firmware and debug libraries for TR10RS1..."
sudo rm -rf \
  "$SYS_PREFIX/lib/firmware/amdgpu" \
  "$SYS_PREFIX/lib/firmware/netronome" \
  "$SYS_PREFIX/lib/firmware/brcm" \
  "$SYS_PREFIX/lib/firmware/ath10k" \
  "$SYS_PREFIX/lib/firmware/mrvl" \
  "$SYS_PREFIX/lib/firmware/radeon" \
  "$SYS_PREFIX/lib/firmware/cypress" \
  "$SYS_PREFIX/lib/firmware/liquidio" \
  "$SYS_PREFIX/lib/firmware/ti-connectivity" \
  "$SYS_PREFIX/lib/firmware/cxgb4" \
  "$SYS_PREFIX/lib/firmware/qed" \
  "$SYS_PREFIX/lib/firmware/nvidia" \
  "$SYS_PREFIX/lib/firmware/libertas" \
  "$SYS_PREFIX/lib/firmware/"iwlwifi-* \
  "$SYS_PREFIX/lib/firmware/phanfw.bin" \
  "$SYS_PREFIX/lib/firmware/intel/"dsp_fw_* \
  "$SYS_PREFIX/lib/firmware/intel/"ibt-* \
  "$SYS_PREFIX/lib/firmware/intel/ipts" \
  "$SYS_PREFIX/lib/libartd.so" \
  "$SYS_PREFIX/lib/libartd-compiler.so" \
  "$SYS_PREFIX/lib/libLLVM90.so" \
  "$SYS_PREFIX/vendor/lib/hw/vulkan.radv.so" \
  "$SYS_PREFIX/vendor/lib/dri/gallium_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/iris_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/nouveau_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/r300_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/r600_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/radeonsi_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/virtio_gpu_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/vmwgfx_dri.so" \
  "$SYS_PREFIX/vendor/lib/dri/i915_dri.so"

# Preinstall official Android-x86 8.1 Intel Houdini (armeabi-v7a Native Bridge) directly in /system
echo "Installing Intel Houdini 8.1 (houdini8_y) for armeabi-v7a ARM translation..."
HOUDINI_URL="${HOUDINI_URL:-http://dl.android-x86.org/houdini/8_y/houdini.sfs}"
HOUDINI_FALLBACK_URL="${HOUDINI_FALLBACK_URL:-https://web.archive.org/web/20250401031344id_/http://dl.android-x86.org/houdini/8_y/houdini.sfs}"
rm -rf "$WORK_DIR/houdini.sfs" "$WORK_DIR/houdini_unpacked"
if ! curl -fL --connect-timeout 15 --retry 2 --retry-delay 2 --retry-all-errors "$HOUDINI_URL" -o "$WORK_DIR/houdini.sfs"; then
  echo "Primary Houdini URL failed; trying Wayback fallback mirror..."
  curl -fL --connect-timeout 20 --retry 5 --retry-delay 3 --retry-all-errors "$HOUDINI_FALLBACK_URL" -o "$WORK_DIR/houdini.sfs"
fi
unsquashfs -f -d "$WORK_DIR/houdini_unpacked" "$WORK_DIR/houdini.sfs"
sudo mkdir -p "$SYS_PREFIX/lib/arm" "$SYS_PREFIX/bin"
sudo cp -a "$WORK_DIR/houdini_unpacked/"* "$SYS_PREFIX/lib/arm/"
HOUDINI_SO="$(find "$SYS_PREFIX/lib/arm" -maxdepth 2 -name 'libhoudini.so' | head -n 1)"
HOUDINI_BIN="$(find "$SYS_PREFIX/lib/arm" -maxdepth 2 -name 'houdini' -type f | head -n 1)"
[ -n "$HOUDINI_SO" ] && [ -s "$HOUDINI_SO" ] || { echo "Error: libhoudini.so not found inside houdini8_y.sfs" >&2; exit 1; }
[ -n "$HOUDINI_BIN" ] && [ -s "$HOUDINI_BIN" ] || { echo "Error: houdini binary not found inside houdini8_y.sfs" >&2; exit 1; }
sudo cp "$HOUDINI_SO" "$SYS_PREFIX/lib/libhoudini.so"
sudo cp "$HOUDINI_BIN" "$SYS_PREFIX/bin/houdini"
sudo chmod 0644 "$SYS_PREFIX/lib/libhoudini.so"
sudo chmod 0755 "$SYS_PREFIX/bin/houdini" "$HOUDINI_BIN"
sudo find "$SYS_PREFIX/lib/arm" -type d -exec chmod 0755 {} +
sudo find "$SYS_PREFIX/lib/arm" -name '*.so*' -exec chmod 0644 {} +
sudo chown -R root:root "$SYS_PREFIX/lib/arm" "$SYS_PREFIX/lib/libhoudini.so" "$SYS_PREFIX/bin/houdini"
ls -lh "$SYS_PREFIX/lib/libhoudini.so" "$SYS_PREFIX/bin/houdini" "$SYS_PREFIX/lib/arm/cpuinfo"
rm -rf "$WORK_DIR/houdini.sfs" "$WORK_DIR/houdini_unpacked"

# Update /system/etc/security/cacerts with modern Mozilla Root CA certificates (adds ISRG Root X1/X2, GTS R1-R4, etc.)
echo "Updating /system/etc/security/cacerts with modern Root CA certificates..."
curl -fL --retry 5 --retry-delay 3 --retry-all-errors "https://curl.se/ca/cacert.pem" -o "$WORK_DIR/cacert.pem"
sudo python3 - "$WORK_DIR/cacert.pem" "$SYS_PREFIX/etc/security/cacerts" <<'PY'
import glob, os, re, subprocess, sys

pem_path, cacerts_dir = sys.argv[1:3]
os.makedirs(cacerts_dir, exist_ok=True)
raw = open(pem_path, "r", encoding="utf-8", errors="ignore").read()
blocks = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", raw, re.S)
assert len(blocks) >= 100, f"Unexpectedly few certs in cacert.pem: {len(blocks)}"

existing_pems = set()
for f in glob.glob(os.path.join(cacerts_dir, "*.[0-9]*")):
    txt = open(f, "r", encoding="utf-8", errors="ignore").read()
    m = re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", txt, re.S)
    if m:
        existing_pems.add(re.sub(r"\s+", "", m.group(0)))

added = 0
for blk in blocks:
    norm = re.sub(r"\s+", "", blk)
    if norm in existing_pems:
        continue
    r_hash = subprocess.run(
        ["openssl", "x509", "-inform", "PEM", "-subject_hash_old", "-noout"],
        input=blk + "\n", text=True, capture_output=True, check=True,
    )
    h = r_hash.stdout.strip()
    assert len(h) == 8, f"Bad subject_hash_old: {h}"
    r_fmt = subprocess.run(
        ["openssl", "x509", "-inform", "PEM", "-text", "-fingerprint"],
        input=blk + "\n", text=True, capture_output=True, check=True,
    )
    idx = 0
    while os.path.exists(os.path.join(cacerts_dir, f"{h}.{idx}")):
        idx += 1
    out_p = os.path.join(cacerts_dir, f"{h}.{idx}")
    open(out_p, "w", encoding="utf-8", newline="\n").write(r_fmt.stdout)
    os.chmod(out_p, 0o644)
    existing_pems.add(norm)
    added += 1

assert os.path.isfile(os.path.join(cacerts_dir, "6187b673.0")), "ISRG Root X1 (6187b673.0) missing!"
assert added >= 20, f"Expected >=20 new modern Root CAs added, got {added}"
total = len(glob.glob(os.path.join(cacerts_dir, "*.[0-9]*")))
print(f"Updated system CA store: added {added} modern Root CAs (total={total}, ISRG Root X1 6187b673.0 verified)")
PY
rm -f "$WORK_DIR/cacert.pem"

# Build compact 1920 MiB ext4 image (491520 * 4096 = 1.875 GiB, safely < 2.0 GiB mmcblk0p15)
sudo sync
sudo mke2fs -t ext4 -d "$WORK_DIR/mnt_sys" -L system -m 0 -b 4096 "$WORK_DIR/system_clean.raw" 491520
sudo chmod 0644 "$WORK_DIR/system_clean.raw"
sudo umount "$WORK_DIR/mnt_sys"
rm -f "$WORK_DIR/system_raw.img"
sudo e2fsck -fy "$WORK_DIR/system_clean.raw" || true

echo "SYS_PREFIX=$SYS_PREFIX"

echo "[6/7] Building Android ramdisk.img (stored inside /system partition root for android-x86 initrd)..."
pushd "$WORK_DIR/ramdisk" >/dev/null
if gzip -t "$WORK_DIR/iso/ramdisk.img" 2>/dev/null; then
  gzip -dc "$WORK_DIR/iso/ramdisk.img" | sudo cpio -idmu --no-absolute-filenames >/dev/null 2>&1
elif xz -t "$WORK_DIR/iso/ramdisk.img" 2>/dev/null; then
  xz -dc "$WORK_DIR/iso/ramdisk.img" | sudo cpio -idmu --no-absolute-filenames >/dev/null 2>&1
else
  sudo cpio -idmu --no-absolute-filenames < "$WORK_DIR/iso/ramdisk.img" >/dev/null 2>&1
fi

sudo mkdir -p ./factory ./config ./logs ./sbin ./res/images/charger ./res/values/charger
sudo cp "$ROOT_DIR/system_mods/res/images/charger/"*.png ./res/images/charger/
sudo chmod 0644 ./res/images/charger/*.png
sudo cp "$ROOT_DIR/system_mods/res/values/charger/animation.txt" ./res/values/charger/animation.txt
sudo chmod 0644 ./res/values/charger/animation.txt
sudo cp "$ROOT_DIR/system_mods/fstab.TR10RS1_1" ./fstab.TR10RS1_1
sudo chmod 0640 ./fstab.TR10RS1_1
sudo cp "$ROOT_DIR/system_mods/init.tr10rs1_go.rc" ./init.tr10rs1_go.rc
sudo chmod 0750 ./init.tr10rs1_go.rc
sudo cp "$ROOT_DIR/system_mods/tr10rs1_postboot.sh" ./sbin/tr10rs1_postboot.sh
sudo chmod 0755 ./sbin/tr10rs1_postboot.sh

# Patch ramdisk default.prop so ro.adb.secure=0 / ro.secure=0 / mtp,adb are active at early boot
if sudo test -f ./default.prop; then
  sudo python3 - ./default.prop <<'PY'
import sys
p = sys.argv[1]
overrides = {
    "ro.secure": "0",
    "ro.adb.secure": "0",
    "ro.debuggable": "1",
    "persist.sys.usb.config": "adb",
    "sys.usb.config": "adb",
    "service.adb.tcp.port": "5555",
    "persist.adb.tcp.port": "5555",
}
seen = set()
out = []
with open(p, "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        s = line.rstrip("\n")
        if s and not s.startswith("#") and "=" in s:
            k, _ = s.split("=", 1)
            if k in overrides:
                out.append(f"{k}={overrides[k]}")
                seen.add(k)
                continue
        out.append(s)
for k, v in overrides.items():
    if k not in seen:
        out.append(f"{k}={v}")
with open(p, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(out) + "\n")
PY
  sudo chmod 0644 ./default.prop
fi

# Patch ramdisk init.usb.configfs.rc to use FunctionFS MTP/PTP (ffs.mtp) + TR10RS1 Windows VID/PIDs
if sudo test -f ./init.usb.configfs.rc; then
  sudo python3 - ./init.usb.configfs.rc <<'PY'
import sys
p = sys.argv[1]
s = open(p, "r", encoding="utf-8").read()
s = s.replace("functions/mtp.gs0", "functions/ffs.mtp")
s = s.replace("functions/ptp.gs1", "functions/ffs.mtp")
pid_map = [
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "adb"', "0x09ef"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "mtp"', "0x0a5e"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "mtp_adb"', "0x0a5f"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "ptp"', "0x0a60"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "ptp_adb"', "0x0a61"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "rndis"', "0x0a62"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "rndis_adb"', "0x0a63"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "midi"', "0x0a64"),
    ('write /config/usb_gadget/g1/configs/b.1/strings/0x409/configuration "midi_adb"', "0x0a65"),
]
for anchor, pid in pid_map:
    assert anchor in s, f"init.usb.configfs.rc anchor not found: {anchor}"
    s = s.replace(
        anchor,
        f"write /config/usb_gadget/g1/idVendor 0x8087\n    write /config/usb_gadget/g1/idProduct {pid}\n    {anchor}",
        1,
    )
open(p, "w", encoding="utf-8", newline="\n").write(s)
print("Patched ramdisk init.usb.configfs.rc for FunctionFS MTP/PTP + TR10RS1 VID/PIDs")
PY
  sudo chmod 0750 ./init.usb.configfs.rc
fi

BASE_INIT_RC=""
for cand in init.android_x86.rc init.x86.rc; do
  if sudo test -f "$cand"; then
    BASE_INIT_RC="$cand"
    break
  fi
done
[ -n "$BASE_INIT_RC" ] || { echo "Error: base x86 init.rc not found in ramdisk" >&2; sudo ls -la >&2; exit 1; }
sudo cp "$BASE_INIT_RC" ./init.TR10RS1_1.rc
# Disable powerbtnd across ALL ramdisk *.rc files (Android 6.0 TR10RS1 disables it; avoids spurious KEY_POWER events)
sudo python3 - <<'PY'
import glob
for p in sorted(glob.glob("./*.rc")):
    lines = open(p, "r", encoding="utf-8", errors="replace").readlines()
    if not any(("powerbtnd" in l or "wpa_supplicant -dd" in l) for l in lines):
        continue
    out = []
    in_pbtnd = False
    for line in lines:
        if line.lstrip().startswith("service powerbtnd"):
            in_pbtnd = True
            out.append("# disabled for TR10RS1: " + line)
            continue
        if in_pbtnd:
            if line.startswith((" ", "\t")) or line.strip() == "":
                out.append("# " + line if line.strip() else line)
                continue
            in_pbtnd = False
        out.append(line)
    # Strip verbose -dd debug flag from wpa_supplicant to save RAM, CPU wakeups, and logd churn
    out = [l.replace("wpa_supplicant -dd", "wpa_supplicant") for l in out]
    open(p, "w", encoding="utf-8", newline="\n").writelines(out)
    print(f"Disabled powerbtnd & stripped wpa_supplicant -dd in ramdisk {p}")
PY
echo "=== Base init RC ($BASE_INIT_RC) mount/fs lines ==="
sudo grep -nE "on fs|mount_all|fstab" ./init.TR10RS1_1.rc || echo "(no mount_all in $BASE_INIT_RC)"
if ! sudo grep -q "mount_all" ./init.TR10RS1_1.rc; then
  printf '\non fs\n    mount_all /fstab.${ro.hardware}\n' | sudo tee -a ./init.tr10rs1_go.rc >/dev/null
fi
if ! sudo grep -q "init.tr10rs1_go.rc" ./init.TR10RS1_1.rc; then
  sudo sh -c '{ printf "import /init.tr10rs1_go.rc\n"; cat ./init.TR10RS1_1.rc; } > ./init.TR10RS1_1.rc.tmp && mv ./init.TR10RS1_1.rc.tmp ./init.TR10RS1_1.rc'
fi
sudo chmod 0750 ./init.TR10RS1_1.rc

for uev in ueventd.android_x86.rc ueventd.x86.rc; do
  if sudo test -f "$uev" && ! sudo test -f ueventd.TR10RS1_1.rc; then
    sudo cp "$uev" ./ueventd.TR10RS1_1.rc
    sudo chmod 0644 ./ueventd.TR10RS1_1.rc
    break
  fi
done

sudo sh -c 'find . | sort | cpio -o -H newc | gzip -9 > ../ramdisk_android.cpio.gz'
popd >/dev/null

# android-x86 first stage: initrd.img (busybox) mounts /system (ROOT=), loads modules, mounts /data (DATA=),
# unpacks /ramdisk.img from the system partition root, then switch_root into Android /init.
sudo debugfs -w -R "write $WORK_DIR/ramdisk_android.cpio.gz ramdisk.img" "$WORK_DIR/system_clean.raw"
sudo debugfs -R "stat ramdisk.img" "$WORK_DIR/system_clean.raw" | head -n 5
sudo debugfs -R "ls -l /" "$WORK_DIR/system_clean.raw" | head -n 40
sudo e2fsck -fy "$WORK_DIR/system_clean.raw" || true

echo "[7/7] Converting system.img to droidboot-compatible Sparse v1.0 (no FILL 0xCAC2) + boot.img..."
python3 "$ROOT_DIR/scripts/raw2simg_droidboot.py" "$WORK_DIR/system_clean.raw" "$RELEASE_DIR/system.img"
rm -f "$WORK_DIR/system_clean.raw"

# Patch android-x86 initrd.img so ROOT (p15) and DATA (p16) auto-detect internal eMMC regardless of mmcblk index
rm -rf "$WORK_DIR/initrd_mod"
mkdir -p "$WORK_DIR/initrd_mod"
pushd "$WORK_DIR/initrd_mod" >/dev/null
gzip -dc "$WORK_DIR/iso/initrd.img" | sudo cpio -idmu --no-absolute-filenames >/dev/null 2>&1
sudo python3 - <<'PY'
import re
p = "init"
s = open(p, "r", encoding="utf-8").read()
needle = "for device in ${ROOT:-"
assert needle in s, "initrd /init ROOT loop needle not found"
inject = (
    "# TR10RS1: auto-detect internal eMMC p15 (system) and p16 (data) regardless of mmcblk index\n"
    "for _p15 in /dev/mmcblk0p15 /dev/mmcblk1p15 /dev/mmcblk2p15 /dev/mmcblk3p15; do\n"
    "\tif [ -b \"$_p15\" ]; then\n"
    "\t\tROOT=\"$_p15\"\n"
    "\t\tDATA=\"${_p15#/dev/}\"\n"
    "\t\tDATA=\"${DATA%p15}p16\"\n"
    "\t\tbreak\n"
    "\tfi\n"
    "done\n"
    + needle
)
s = s.replace(needle, inject, 1)
# Silence "Detecting Android-x86..." and " found at ..." boot console messages
s = re.sub(r'echo[^\n]*Detecting Android-x86[^\n]*', ': # silenced Detecting Android-x86', s)
s = re.sub(r'echo[^\n]*found at [^\n]*', ': # silenced found at', s)
s = s.replace('echo -n .', ': # silenced dot')
open(p, "w", encoding="utf-8", newline="\n").write(s)
print("Patched initrd /init for dynamic TR10RS1 eMMC p15/p16 detection + silent boot")
PY
sudo sh -c 'find . | sort | cpio -o -H newc | gzip -9 > ../initrd_patched.img'
popd >/dev/null

ACPI_CPIO="$ROOT_DIR/kernel/acpi/tr10rs1_touch.cpio"
[ -s "$ACPI_CPIO" ] || ACPI_CPIO="$KERNEL_OUT/acpi_override.cpio"
cat "$ACPI_CPIO" "$WORK_DIR/initrd_patched.img" > "$WORK_DIR/ramdisk_combined.img"

mkbootimg \
  --kernel "$KERNEL_OUT/bzImage" \
  --ramdisk "$WORK_DIR/ramdisk_combined.img" \
  --base 0x80000000 \
  --kernel_offset 0x00008000 \
  --ramdisk_offset 0x02000000 \
  --tags_offset 0x00000100 \
  --pagesize 2048 \
  --cmdline "nokaslr mitigations=off audit=0 nmi_watchdog=0 quiet loglevel=0 console=ttyS0,115200n8 vt.global_cursor_default=0 reboot=efi,warm security=selinux androidboot.selinux=permissive androidboot.hardware=TR10RS1_1 ROOT=/dev/mmcblk2p15 DATA=mmcblk2p16 SETUPWIZARD=0 androidboot.spid=0000:0000:0000:0007:0000:0007 androidboot.serialno=01234567890123456789 panic=40 i915.modeset=1 drm.vblankoffdelay=1" \
  --output "$RELEASE_DIR/boot.img"

cp "$ROOT_DIR/flash/partition.tbl" "$RELEASE_DIR/partition.tbl"
cp "$ROOT_DIR/flash/flash_tr10rs1.sh" "$RELEASE_DIR/flash_tr10rs1.sh"
cp "$ROOT_DIR/flash/flash_tr10rs1.bat" "$RELEASE_DIR/flash_tr10rs1.bat"
chmod +x "$RELEASE_DIR/flash_tr10rs1.sh"

pushd "$ROOT_DIR/out" >/dev/null
zip -r -9 "ROM.ANDROID.8.1.GO.TR10RS1.zip" "ROM_ANDROID_8.1_GO_TR10RS1"
sha256sum "ROM.ANDROID.8.1.GO.TR10RS1.zip" > "ROM.ANDROID.8.1.GO.TR10RS1.zip.sha256"
popd >/dev/null

ls -lh "$ROOT_DIR/out/ROM.ANDROID.8.1.GO.TR10RS1.zip"
echo "ROM_BUILD_OK"
