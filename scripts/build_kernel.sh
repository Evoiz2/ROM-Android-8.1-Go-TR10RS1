#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out/kernel_out}"
LINUX_DIR="${LINUX_DIR:-$ROOT_DIR/work/linux}"
KERNEL_REPO="${KERNEL_REPO:-https://github.com/Evoiz2/kernel-tr10rs1-6.6.git}"
KERNEL_BRANCH="${KERNEL_BRANCH:-tr10rs1-6.6}"
# Pinned exact commit SHA (tag tr10rs1-6.6-r3 over Darkmatter-kernel crimson @ 447ff15184f6dd2e0d010f7fba9af1d886bd7443)
KERNEL_COMMIT="${KERNEL_COMMIT:-7502e0bf5db523a731aedb4ee76a1009d350e45f}"

mkdir -p "$OUT_DIR" "$(dirname "$LINUX_DIR")"

if [ ! -d "$LINUX_DIR/.git" ]; then
  echo "[1/5] Fetching pinned kernel $KERNEL_REPO @ $KERNEL_COMMIT ($KERNEL_BRANCH)..."
  mkdir -p "$LINUX_DIR"
  git -C "$LINUX_DIR" init -q
  git -C "$LINUX_DIR" remote add origin "$KERNEL_REPO"
  git -C "$LINUX_DIR" fetch --depth=1 origin "$KERNEL_COMMIT"
  git -C "$LINUX_DIR" checkout -q --detach FETCH_HEAD
else
  CUR_SHA="$(git -C "$LINUX_DIR" rev-parse HEAD 2>/dev/null || true)"
  if [ "$CUR_SHA" != "$KERNEL_COMMIT" ]; then
    echo "[1/5] Updating cached kernel tree to pinned commit $KERNEL_COMMIT..."
    git -C "$LINUX_DIR" remote set-url origin "$KERNEL_REPO"
    git -C "$LINUX_DIR" fetch --depth=1 origin "$KERNEL_COMMIT"
    git -C "$LINUX_DIR" checkout -q --detach FETCH_HEAD
  fi
fi

ACTUAL_SHA="$(git -C "$LINUX_DIR" rev-parse HEAD)"
if [ "$ACTUAL_SHA" != "$KERNEL_COMMIT" ]; then
  echo "FATAL: kernel HEAD ($ACTUAL_SHA) does not match pinned KERNEL_COMMIT ($KERNEL_COMMIT)!" >&2
  exit 1
fi
echo "Pinned kernel verified: $ACTUAL_SHA"

CC_BIN="${CC_BIN:-gcc}"
LLVM_FLAG=""
if [ "${LLVM:-0}" = "1" ] && command -v clang >/dev/null 2>&1; then
  CC_BIN=clang
  LLVM_FLAG="LLVM=1"
fi
command -v "$CC_BIN" >/dev/null 2>&1 || CC_BIN=gcc
USE_CCACHE="${USE_CCACHE:-1}"
if [ "$USE_CCACHE" = "1" ] && command -v ccache >/dev/null 2>&1; then
  CC_WRAPPER="ccache $CC_BIN"
else
  CC_WRAPPER="$CC_BIN"
fi

echo "[2/5] Configuring TR10RS1 Kernel 6.6 LTS x86_64 + TR10RS1 fragment (CC=$CC_WRAPPER ${LLVM_FLAG})..."
pushd "$LINUX_DIR" >/dev/null
make ARCH=x86_64 $LLVM_FLAG CC="$CC_WRAPPER" HOSTCC="$CC_BIN" android-x86_64_defconfig
./scripts/kconfig/merge_config.sh -m .config "$ROOT_DIR/kernel/tr10rs1_66.fragment"
make ARCH=x86_64 $LLVM_FLAG CC="$CC_WRAPPER" HOSTCC="$CC_BIN" olddefconfig

echo "=== Verifying critical built-in Kernel 6.6 options ==="
grep -E "^CONFIG_(64BIT|IA32_EMULATION|MSILVERMONT|CC_IS_CLANG|LTO_CLANG_THIN|AUDIT|SECURITY_SELINUX|TCP_CONG_BBR|DEFAULT_TCP_CONG|ASHMEM|ANDROID_BINDER_IPC|SYNC_FILE|SW_SYNC|FUSE_FS|LRU_GEN|ZRAM|MMC_BLOCK_MINORS|DRM_I915|PWM_LPSS|BACKLIGHT_PWM|X86_ANDROID_TABLETS|TOUCHSCREEN_GOODIX|ACPI_TABLE_UPGRADE|USB_DWC3|PHY_TUSB1210|ANDROID_USB_CONFIGFS_UEVENT|EXTCON_AXP288|AXP288_CHARGER|AXP288_FUEL_GAUGE|BMC150_ACCEL_I2C|SND_SOC_INTEL_BYTCR_RT5640_MACH|SND_SOC_RT5640|RTL8723BS|VIDEO_ATOMISP|VIDEO_OV2680|VIDEO_ATOMISP_GC0310)=" .config || true
for req in CONFIG_SECURITY_SELINUX CONFIG_AUDIT CONFIG_ASHMEM CONFIG_ANDROID_BINDER_IPC CONFIG_DRM_I915 CONFIG_MMC_BLOCK CONFIG_EXT4_FS CONFIG_MSILVERMONT CONFIG_TCP_CONG_BBR; do
  grep -q "^${req}=y$" .config || { echo "FATAL: ${req}=y missing in .config!" >&2; exit 1; }
done
for reqm in CONFIG_SND_SOC_INTEL_BYTCR_RT5640_MACH CONFIG_SND_SOC_RT5640 CONFIG_RTL8723BS CONFIG_VIDEO_ATOMISP CONFIG_VIDEO_OV2680 CONFIG_VIDEO_ATOMISP_GC0310; do
  grep -q "^${reqm}=[ym]$" .config || { echo "FATAL: ${reqm} missing in .config!" >&2; exit 1; }
done

echo "[3/5] Building bzImage and modules (ARCH=x86_64 with IA32_EMULATION)..."
make -j"$(nproc)" ARCH=x86_64 $LLVM_FLAG CC="$CC_WRAPPER" HOSTCC="$CC_BIN" bzImage modules
if [ "$USE_CCACHE" = "1" ] && command -v ccache >/dev/null 2>&1; then
  ccache -s || true
fi

rm -rf "$OUT_DIR/modules"
mkdir -p "$OUT_DIR/modules"
make ARCH=x86_64 $LLVM_FLAG INSTALL_MOD_PATH="$OUT_DIR/modules" INSTALL_MOD_STRIP=1 modules_install
rm -f "$OUT_DIR/modules/lib/modules/"*/build "$OUT_DIR/modules/lib/modules/"*/source
cp arch/x86/boot/bzImage "$OUT_DIR/bzImage"
popd >/dev/null

echo "[4/5] Compiling ACPI SSDT for Goodix GT9271..."
ACPI_STAGE="$ROOT_DIR/work/acpi_stage"
rm -rf "$ACPI_STAGE"
mkdir -p "$ACPI_STAGE/kernel/firmware/acpi"
iasl -p "$ACPI_STAGE/kernel/firmware/acpi/goodix_gt9271" "$ROOT_DIR/kernel/acpi/goodix_gt9271.asl"
cp "$ACPI_STAGE/kernel/firmware/acpi/goodix_gt9271.aml" "$OUT_DIR/goodix_gt9271.aml"

echo "[5/5] Creating early initrd ACPI override CPIO..."
pushd "$ACPI_STAGE" >/dev/null
find kernel | sort | cpio -o -H newc > "$OUT_DIR/acpi_override.cpio"
popd >/dev/null

file "$OUT_DIR/bzImage"
ls -lh "$OUT_DIR/bzImage" "$OUT_DIR/goodix_gt9271.aml" "$OUT_DIR/acpi_override.cpio"
echo "KERNEL_BUILD_OK"
