#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out/kernel_out}"
LINUX_DIR="${LINUX_DIR:-$ROOT_DIR/work/linux}"
KERNEL_REPO="${KERNEL_REPO:-https://github.com/maurossi/linux.git}"
KERNEL_BRANCH="${KERNEL_BRANCH:-kernel-4.19.x_si}"

mkdir -p "$OUT_DIR" "$(dirname "$LINUX_DIR")"

if [ ! -d "$LINUX_DIR/.git" ]; then
  echo "[1/5] Cloning $KERNEL_REPO ($KERNEL_BRANCH)..."
  git clone --depth=1 --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$LINUX_DIR"
fi

CC_BIN="${CC_BIN:-gcc-10}"
command -v "$CC_BIN" >/dev/null 2>&1 || CC_BIN=gcc
echo "[2/5] Configuring Android-x86 4.19 x86_64 + TR10RS1 Go fragment (CC=$CC_BIN)..."
pushd "$LINUX_DIR" >/dev/null
make ARCH=x86_64 CC="$CC_BIN" HOSTCC="$CC_BIN" android-x86_64_defconfig
./scripts/kconfig/merge_config.sh -m .config "$ROOT_DIR/kernel/tr10rs1_81go.fragment"
make ARCH=x86_64 CC="$CC_BIN" HOSTCC="$CC_BIN" olddefconfig

echo "=== Verifying critical built-in kernel options ==="
grep -E "^CONFIG_(64BIT|IA32_EMULATION|EFI_STUB|FB_EFI|DRM_I915|PWM_LPSS|BACKLIGHT_PWM|SDCARD_FS|USB_DWC3|USB_CONFIGFS_F_FS|ZSMALLOC|ZRAM|TOUCHSCREEN_GOODIX|ACPI_TABLE_UPGRADE|AXP288_FUEL_GAUGE)=" .config || true

# Fix GCC 10+ -fno-common multiple definition of __force_order in 4.19 x86_64 boot/compressed
grep -q -- "-fcommon" arch/x86/boot/compressed/Makefile || echo 'KBUILD_CFLAGS += -fcommon' >> arch/x86/boot/compressed/Makefile

# Fix maurossi/linux 4.19 custom do_invalid_op() missing fixup_bug() for kernel-mode WARN() traps
python3 - <<'PY'
p = "arch/x86/kernel/traps.c"
s = open(p, "r", encoding="utf-8").read()
needle = "\tprev_state = exception_enter();\n\n\tif (copy_from_user((void *)&opcode.byte[0],"
patch = (
    "\tprev_state = exception_enter();\n\n"
    "\tif (!user_mode(regs)) {\n"
    "\t\tdo_error_trap(regs, error_code, \"invalid opcode\", X86_TRAP_UD, SIGILL);\n"
    "\t\texception_exit(prev_state);\n"
    "\t\treturn;\n"
    "\t}\n\n"
    "\tif (copy_from_user((void *)&opcode.byte[0],"
)
if "do_error_trap(regs, error_code, \"invalid opcode\"" not in s:
    assert needle in s, "traps.c do_invalid_op needle not found"
    open(p, "w", encoding="utf-8", newline="\n").write(s.replace(needle, patch, 1))
    print("Patched arch/x86/kernel/traps.c for kernel-mode WARN/BUG fixup")

p2 = "drivers/pinctrl/intel/pinctrl-baytrail.c"
s2 = open(p2, "r", encoding="utf-8").read()
old_warn = (
    "\t\tWARN(readl(conf_reg) & BYT_DIRECT_IRQ_EN,\n"
    "\t\t     \"Potential Error: Setting GPIO with direct_irq_en to output\");"
)
new_info = (
    "\t\tif (readl(conf_reg) & BYT_DIRECT_IRQ_EN)\n"
    "\t\t\tdev_info_once(&vg->pdev->dev,\n"
    "\t\t\t\t      \"Potential Error: Setting GPIO with direct_irq_en to output\\n\");"
)
if old_warn in s2:
    open(p2, "w", encoding="utf-8", newline="\n").write(s2.replace(old_warn, new_info, 1))
    print("Patched drivers/pinctrl/intel/pinctrl-baytrail.c WARN -> dev_info_once")

# Allow TR10RS1 Goodix GT9271 INT (SUS GPIO 3 / INT33FC:02 pin 3) in GPIO IRQ domain
# by clearing BIOS-left BYT_DIRECT_IRQ_EN before byt_gpio_irq_init_hw() excludes it.
s2 = open(p2, "r", encoding="utf-8").read()
old_irq_excl = (
    "\t\tvalue = readl(reg);\n"
    "\t\tif (value & BYT_DIRECT_IRQ_EN) {\n"
    "\t\t\tclear_bit(i, gc->irq.valid_mask);"
)
new_irq_excl = (
    "\t\tvalue = readl(reg);\n"
    "\t\tif (!strcmp(vg->soc_data->uid, BYT_SUS_ACPI_UID) && i == 3 &&\n"
    "\t\t    (value & BYT_DIRECT_IRQ_EN)) {\n"
    "\t\t\tvalue &= ~BYT_DIRECT_IRQ_EN;\n"
    "\t\t\twritel(value, reg);\n"
    "\t\t\tdev_info(dev, \"TR10RS1: cleared direct_irq_en on SUS GPIO 3 (Goodix INT)\\n\");\n"
    "\t\t}\n"
    "\t\tif (value & BYT_DIRECT_IRQ_EN) {\n"
    "\t\t\tclear_bit(i, gc->irq.valid_mask);"
)
if "TR10RS1: cleared direct_irq_en on SUS GPIO 3" not in s2:
    assert old_irq_excl in s2, "pinctrl-baytrail.c irq valid_mask needle not found"
    open(p2, "w", encoding="utf-8", newline="\n").write(s2.replace(old_irq_excl, new_irq_excl, 1))
    print("Patched drivers/pinctrl/intel/pinctrl-baytrail.c for TR10RS1 Goodix SUS GPIO 3 IRQ")

# Enable Intel xHCI USB dual-role switch on Bay Trail (PCI 8086:0f35) + axp288_extcon binding
p3 = "drivers/usb/host/xhci-pci.c"
s3 = open(p3, "r", encoding="utf-8").read()
old_xhci = (
    "\tif (pdev->vendor == PCI_VENDOR_ID_INTEL &&\n"
    "\t    (pdev->device == PCI_DEVICE_ID_INTEL_CHERRYVIEW_XHCI ||\n"
    "\t     pdev->device == PCI_DEVICE_ID_INTEL_SUNRISEPOINT_LP_XHCI ||\n"
    "\t     pdev->device == PCI_DEVICE_ID_INTEL_APL_XHCI))\n"
    "\t\txhci->quirks |= XHCI_INTEL_USB_ROLE_SW;"
)
new_xhci = (
    "\tif (pdev->vendor == PCI_VENDOR_ID_INTEL &&\n"
    "\t    (pdev->device == 0x0f35 ||\n"
    "\t     pdev->device == PCI_DEVICE_ID_INTEL_CHERRYVIEW_XHCI ||\n"
    "\t     pdev->device == PCI_DEVICE_ID_INTEL_SUNRISEPOINT_LP_XHCI ||\n"
    "\t     pdev->device == PCI_DEVICE_ID_INTEL_APL_XHCI))\n"
    "\t\txhci->quirks |= XHCI_INTEL_USB_ROLE_SW;"
)
if "pdev->device == 0x0f35" not in s3:
    assert old_xhci in s3, "xhci-pci.c XHCI_INTEL_USB_ROLE_SW needle not found"
    open(p3, "w", encoding="utf-8", newline="\n").write(s3.replace(old_xhci, new_xhci, 1))
    print("Patched drivers/usb/host/xhci-pci.c for Bay Trail 0x0f35 USB role switch")

p4 = "drivers/extcon/extcon-axp288.c"
s4 = open(p4, "r", encoding="utf-8").read()
old_axp = "\t{ X86_VENDOR_INTEL, 6, INTEL_FAM6_ATOM_AIRMONT, X86_FEATURE_ANY },\n\t{}\n};"
new_axp = (
    "\t{ X86_VENDOR_INTEL, 6, INTEL_FAM6_ATOM_AIRMONT, X86_FEATURE_ANY },\n"
    "\t{ X86_VENDOR_INTEL, 6, INTEL_FAM6_ATOM_SILVERMONT, X86_FEATURE_ANY },\n"
    "\t{}\n};"
)
if "INTEL_FAM6_ATOM_SILVERMONT" not in s4:
    assert old_axp in s4, "extcon-axp288.c cherry_trail_cpu_ids needle not found"
    open(p4, "w", encoding="utf-8", newline="\n").write(s4.replace(old_axp, new_axp, 1))
    print("Patched drivers/extcon/extcon-axp288.c for Bay Trail Silvermont USB role switch")
PY

echo "[3/5] Building bzImage and modules (ARCH=x86_64 with IA32_EMULATION)..."
make -j"$(nproc)" ARCH=x86_64 CC="$CC_BIN" HOSTCC="$CC_BIN" bzImage modules

rm -rf "$OUT_DIR/modules"
mkdir -p "$OUT_DIR/modules"
make ARCH=x86_64 INSTALL_MOD_PATH="$OUT_DIR/modules" INSTALL_MOD_STRIP=1 modules_install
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
