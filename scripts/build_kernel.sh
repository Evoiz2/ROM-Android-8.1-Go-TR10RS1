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
grep -E "^CONFIG_(64BIT|IA32_EMULATION|EFI_STUB|FB_EFI|DRM_I915|PWM_LPSS|BACKLIGHT_PWM|SDCARD_FS|USB_DWC3|USB_DWC3_ULPI|USB_ULPI_BUS|PHY_TUSB1210|USB_CONFIGFS_F_FS|ZSMALLOC|ZRAM|TOUCHSCREEN_GOODIX|ACPI_TABLE_UPGRADE|AXP288_FUEL_GAUGE)=" .config || true

# Fix GCC 10+ -fno-common multiple definition of __force_order in 4.19 x86_64 boot/compressed
grep -q -- "-fcommon" arch/x86/boot/compressed/Makefile || echo 'KBUILD_CFLAGS += -fcommon' >> arch/x86/boot/compressed/Makefile

# Apply verified TR10RS1 hardware patches to maurossi/linux kernel-4.19.x_si
python3 - <<'PY'
# 1) Fix maurossi/linux 4.19 custom do_invalid_op() missing fixup_bug() for kernel-mode WARN() traps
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

# 2) Bay Trail pinctrl:
#    - Downgrade noisy direct_irq_en WARN -> dev_info_once
#    - Clear BIOS direct_irq_en on SUS GPIO 3 (Goodix GT9271 INT)
#    - Switch SCORE pin 94 (SIO_PWM0) from BIOS GPIO HIGH (mux:0) to LPSS PWM0 (mux:1, val=0x05)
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
    s2 = s2.replace(old_warn, new_info, 1)
    print("Patched pinctrl-baytrail.c WARN -> dev_info_once")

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
    "\t\tif (!strcmp(vg->soc_data->uid, BYT_SCORE_ACPI_UID) && i == 94) {\n"
    "\t\t\tvoid __iomem *val_reg = byt_gpio_reg(vg, pin, BYT_VAL_REG);\n"
    "\t\t\tvalue = (value & ~BYT_PIN_MUX) | 1;\n"
    "\t\t\twritel(value, reg);\n"
    "\t\t\tif (val_reg)\n"
    "\t\t\t\twritel(0x05, val_reg);\n"
    "\t\t\tdev_info(dev, \"TR10RS1: switched SCORE pin 94 (SIO_PWM0) to mux:1 for LPSS PWM0\\n\");\n"
    "\t\t}\n"
    "\t\tif (value & BYT_DIRECT_IRQ_EN) {\n"
    "\t\t\tclear_bit(i, gc->irq.valid_mask);"
)
if "TR10RS1: switched SCORE pin 94 (SIO_PWM0)" not in s2:
    assert old_irq_excl in s2, "pinctrl-baytrail.c irq valid_mask needle not found"
    s2 = s2.replace(old_irq_excl, new_irq_excl, 1)
    open(p2, "w", encoding="utf-8", newline="\n").write(s2)
    print("Patched pinctrl-baytrail.c for Goodix SUS GPIO 3 & SIO_PWM0 mux:1")

# 3) LPSS PWM0 (80860F09:00): register pwm_lookup for i915 backlight & probe at fs_initcall (before i915)
p3 = "drivers/pwm/pwm-lpss-platform.c"
s3 = open(p3, "r", encoding="utf-8").read()
if "tr10rs1_pwm_lookup" not in s3:
    inc_old = "#include <linux/pm_runtime.h>\n"
    inc_new = (
        "#include <linux/pm_runtime.h>\n"
        "#include <linux/pwm.h>\n\n"
        "static struct pwm_lookup tr10rs1_pwm_lookup[] = {\n"
        "\tPWM_LOOKUP(\"80860F09:00\", 0, \"0000:00:02.0\", \"pwm_backlight\",\n"
        "\t\t   31208, PWM_POLARITY_NORMAL),\n"
        "};\n"
    )
    assert inc_old in s3, "pwm-lpss-platform.c include needle not found"
    s3 = s3.replace(inc_old, inc_new, 1)

    probe_old = "\tpm_runtime_enable(&pdev->dev);\n\n\treturn 0;"
    probe_new = (
        "\tpm_runtime_enable(&pdev->dev);\n\n"
        "\tif (!strcmp(dev_name(&pdev->dev), \"80860F09:00\")) {\n"
        "\t\tpwm_add_table(tr10rs1_pwm_lookup, ARRAY_SIZE(tr10rs1_pwm_lookup));\n"
        "\t\tdev_info(&pdev->dev, \"TR10RS1: registered LPSS PWM0 backlight lookup (32kHz)\\n\");\n"
        "\t}\n\n"
        "\treturn 0;"
    )
    assert probe_old in s3, "pwm-lpss-platform.c probe needle not found"
    s3 = s3.replace(probe_old, probe_new, 1)

    init_old = "module_platform_driver(pwm_lpss_driver_platform);"
    init_new = (
        "static int __init pwm_lpss_platform_init(void)\n"
        "{\n"
        "\treturn platform_driver_register(&pwm_lpss_driver_platform);\n"
        "}\n"
        "fs_initcall(pwm_lpss_platform_init);"
    )
    assert init_old in s3, "pwm-lpss-platform.c module_platform_driver needle not found"
    s3 = s3.replace(init_old, init_new, 1)
    open(p3, "w", encoding="utf-8", newline="\n").write(s3)
    print("Patched drivers/pwm/pwm-lpss-platform.c for early LPSS PWM0 lookup")

# 4) Intel i915 panel backlight: use LPSS PWM0 (32 kHz / 31208 ns) on Valleyview eDP,
#    properly disable PWM at brightness=0 (true screen-off on sleep), with safe VLV fallback
p4 = "drivers/gpu/drm/i915/intel_panel.c"
s4 = open(p4, "r", encoding="utf-8").read()
if "TR10RS1_LPSS_PWM_BL" not in s4:
    per_old = "#define CRC_PMIC_PWM_PERIOD_NS\t21333"
    per_new = "#define CRC_PMIC_PWM_PERIOD_NS\t31208 /* TR10RS1_LPSS_PWM_BL: 32 kHz */"
    assert per_old in s4, "intel_panel.c CRC_PMIC_PWM_PERIOD_NS needle not found"
    s4 = s4.replace(per_old, per_new, 1)

    set_old = (
        "static void pwm_set_backlight(const struct drm_connector_state *conn_state, u32 level)\n"
        "{\n"
        "\tstruct intel_panel *panel = &to_intel_connector(conn_state->connector)->panel;\n"
        "\tint duty_ns = DIV_ROUND_UP(level * CRC_PMIC_PWM_PERIOD_NS, panel->backlight.max);\n\n"
        "\tpwm_config(panel->backlight.pwm, duty_ns, CRC_PMIC_PWM_PERIOD_NS);\n"
        "}"
    )
    set_new = (
        "static void pwm_set_backlight(const struct drm_connector_state *conn_state, u32 level)\n"
        "{\n"
        "\tstruct intel_panel *panel = &to_intel_connector(conn_state->connector)->panel;\n"
        "\tint duty_ns = DIV_ROUND_UP(level * CRC_PMIC_PWM_PERIOD_NS, panel->backlight.max);\n\n"
        "\tif (level == 0) {\n"
        "\t\tpwm_config(panel->backlight.pwm, 0, CRC_PMIC_PWM_PERIOD_NS);\n"
        "\t\tpwm_disable(panel->backlight.pwm);\n"
        "\t} else {\n"
        "\t\tpwm_config(panel->backlight.pwm, duty_ns, CRC_PMIC_PWM_PERIOD_NS);\n"
        "\t\tpwm_enable(panel->backlight.pwm);\n"
        "\t}\n"
        "}"
    )
    assert set_old in s4, "intel_panel.c pwm_set_backlight needle not found"
    s4 = s4.replace(set_old, set_new, 1)

    setup_old = (
        "\tpanel->backlight.pwm = pwm_get(dev->dev, \"pwm_backlight\");\n"
        "\tif (IS_ERR(panel->backlight.pwm)) {\n"
        "\t\tDRM_ERROR(\"Failed to own the pwm chip\\n\");\n"
        "\t\tpanel->backlight.pwm = NULL;\n"
        "\t\treturn -ENODEV;\n"
        "\t}\n\n"
        "\t/*\n"
        "\t * FIXME: pwm_apply_args() should be removed when switching to\n"
        "\t * the atomic PWM API.\n"
        "\t */\n"
        "\tpwm_apply_args(panel->backlight.pwm);\n\n"
        "\tretval = pwm_config(panel->backlight.pwm, CRC_PMIC_PWM_PERIOD_NS,\n"
        "\t\t\t    CRC_PMIC_PWM_PERIOD_NS);"
    )
    setup_new = (
        "\tpanel->backlight.pwm = pwm_get(dev->dev, \"pwm_backlight\");\n"
        "\tif (IS_ERR(panel->backlight.pwm)) {\n"
        "\t\tDRM_ERROR(\"PWM backlight unavailable, falling back to VLV backlight\\n\");\n"
        "\t\tpanel->backlight.pwm = NULL;\n"
        "\t\tpanel->backlight.setup = vlv_setup_backlight;\n"
        "\t\tpanel->backlight.enable = vlv_enable_backlight;\n"
        "\t\tpanel->backlight.disable = vlv_disable_backlight;\n"
        "\t\tpanel->backlight.set = vlv_set_backlight;\n"
        "\t\tpanel->backlight.get = vlv_get_backlight;\n"
        "\t\tpanel->backlight.hz_to_pwm = vlv_hz_to_pwm;\n"
        "\t\treturn vlv_setup_backlight(connector, pipe);\n"
        "\t}\n\n"
        "\t/*\n"
        "\t * FIXME: pwm_apply_args() should be removed when switching to\n"
        "\t * the atomic PWM API.\n"
        "\t */\n"
        "\tpwm_apply_args(panel->backlight.pwm);\n\n"
        "\tretval = pwm_config(panel->backlight.pwm, CRC_PMIC_PWM_PERIOD_NS,\n"
        "\t\t\t    CRC_PMIC_PWM_PERIOD_NS);\n"
        "\tif (!retval)\n"
        "\t\tpwm_enable(panel->backlight.pwm);"
    )
    assert setup_old in s4, "intel_panel.c pwm_setup_backlight needle not found"
    s4 = s4.replace(setup_old, setup_new, 1)

    sel_old = "\tif (connector->base.connector_type == DRM_MODE_CONNECTOR_DSI) {"
    sel_new = (
        "\tif (connector->base.connector_type == DRM_MODE_CONNECTOR_DSI ||\n"
        "\t    (IS_VALLEYVIEW(dev_priv) &&\n"
        "\t     connector->base.connector_type == DRM_MODE_CONNECTOR_eDP)) {"
    )
    assert sel_old in s4, "intel_panel.c VLV connector_type needle not found"
    s4 = s4.replace(sel_old, sel_new, 1)
    open(p4, "w", encoding="utf-8", newline="\n").write(s4)
    print("Patched drivers/gpu/drm/i915/intel_panel.c for Valleyview LPSS PWM0 eDP backlight")

# 5) Audio bytcr_rt5640: native TR10RS1 DMI quirk (SSP0 -> AIF1, 25 MHz MCLK, IN3 diff mic)
#    + external 3.5mm headphone jack detection on SUS GPIO 27 (INT33FC:02 pin 27, active-high)
p5 = "sound/soc/intel/boards/bytcr_rt5640.c"
s5 = open(p5, "r", encoding="utf-8").read()
if "TR10RS1_EXT_HP_JACK" not in s5:
    inc5_old = "#include <linux/dmi.h>\n"
    inc5_new = (
        "#include <linux/dmi.h>\n"
        "#include <linux/gpio/machine.h>\n"
    )
    assert inc5_old in s5, "bytcr_rt5640.c dmi.h needle not found"
    s5 = s5.replace(inc5_old, inc5_new, 1)

    dmi_old = "static const struct dmi_system_id byt_rt5640_quirk_table[] = {\n"
    dmi_new = (
        "/* TR10RS1_EXT_HP_JACK: external 3.5mm HP detect on INT33FC:02 (SUS) pin 27, active-high */\n"
        "static struct gpiod_lookup_table tr10rs1_hp_gpio_table = {\n"
        "\t.dev_id = \"bytcr_rt5640\",\n"
        "\t.table = {\n"
        "\t\tGPIO_LOOKUP(\"INT33FC:02\", 27, \"hp-det\", GPIO_ACTIVE_HIGH),\n"
        "\t\t{}\n"
        "\t},\n"
        "};\n\n"
        "static struct snd_soc_jack_gpio tr10rs1_hp_gpio = {\n"
        "\t.name = \"hp-det\",\n"
        "\t.report = SND_JACK_HEADPHONE,\n"
        "\t.invert = 0,\n"
        "\t.debounce_time = 200,\n"
        "};\n\n"
        "static bool tr10rs1_hp_table_added;\n\n"
        "static const struct dmi_system_id byt_rt5640_quirk_table[] = {\n"
        "\t{\t/* Canaima / ECS TR10RS1 (BayTrail Platform, BIOS FHBYT10A.86A.0044 X64) */\n"
        "\t\t.matches = {\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_SYS_VENDOR, \"Intel Corporation\"),\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_PRODUCT_NAME, \"BayTrail Platform\"),\n"
        "\t\t\tDMI_MATCH(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044\"),\n"
        "\t\t},\n"
        "\t\t.driver_data = (void *)(BYT_RT5640_IN3_MAP |\n"
        "\t\t\t\t\tBYT_RT5640_DIFF_MIC |\n"
        "\t\t\t\t\tBYT_RT5640_SSP0_AIF1 |\n"
        "\t\t\t\t\tBYT_RT5640_MCLK_EN |\n"
        "\t\t\t\t\tBYT_RT5640_MCLK_25MHZ),\n"
        "\t},\n"
    )
    assert dmi_old in s5, "bytcr_rt5640.c quirk_table needle not found"
    s5 = s5.replace(dmi_old, dmi_new, 1)

    jack_old = (
        "\tif (BYT_RT5640_JDSRC(byt_rt5640_quirk)) {\n"
        "\t\tret = snd_soc_card_jack_new(card, \"Headset\",\n"
        "\t\t\t\t\t    SND_JACK_HEADSET | SND_JACK_BTN_0,\n"
        "\t\t\t\t\t    &priv->jack, rt5640_pins,\n"
        "\t\t\t\t\t    ARRAY_SIZE(rt5640_pins));\n"
        "\t\tif (ret) {\n"
        "\t\t\tdev_err(card->dev, \"Jack creation failed %d\\n\", ret);\n"
        "\t\t\treturn ret;\n"
        "\t\t}\n"
        "\t\tsnd_jack_set_key(priv->jack.jack, SND_JACK_BTN_0,\n"
        "\t\t\t\t KEY_PLAYPAUSE);\n"
        "\t\tsnd_soc_component_set_jack(component, &priv->jack, NULL);\n"
        "\t}"
    )
    jack_new = (
        "\tif (BYT_RT5640_JDSRC(byt_rt5640_quirk)) {\n"
        "\t\tret = snd_soc_card_jack_new(card, \"Headset\",\n"
        "\t\t\t\t\t    SND_JACK_HEADSET | SND_JACK_BTN_0,\n"
        "\t\t\t\t\t    &priv->jack, rt5640_pins,\n"
        "\t\t\t\t\t    ARRAY_SIZE(rt5640_pins));\n"
        "\t\tif (ret) {\n"
        "\t\t\tdev_err(card->dev, \"Jack creation failed %d\\n\", ret);\n"
        "\t\t\treturn ret;\n"
        "\t\t}\n"
        "\t\tsnd_jack_set_key(priv->jack.jack, SND_JACK_BTN_0,\n"
        "\t\t\t\t KEY_PLAYPAUSE);\n"
        "\t\tsnd_soc_component_set_jack(component, &priv->jack, NULL);\n"
        "\t} else if (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\tret = snd_soc_card_jack_new(card, \"Headset\",\n"
        "\t\t\t\t\t    SND_JACK_HEADPHONE,\n"
        "\t\t\t\t\t    &priv->jack, rt5640_pins,\n"
        "\t\t\t\t\t    ARRAY_SIZE(rt5640_pins));\n"
        "\t\tif (!ret) {\n"
        "\t\t\tif (!tr10rs1_hp_table_added) {\n"
        "\t\t\t\ttr10rs1_hp_gpio_table.dev_id = dev_name(card->dev);\n"
        "\t\t\t\tgpiod_add_lookup_table(&tr10rs1_hp_gpio_table);\n"
        "\t\t\t\ttr10rs1_hp_table_added = true;\n"
        "\t\t\t}\n"
        "\t\t\tret = snd_soc_jack_add_gpiods(card->dev, &priv->jack,\n"
        "\t\t\t\t\t\t      1, &tr10rs1_hp_gpio);\n"
        "\t\t\tif (ret)\n"
        "\t\t\t\tdev_warn(card->dev, \"TR10RS1: HP GPIO jack failed: %d\\n\", ret);\n"
        "\t\t\telse\n"
        "\t\t\t\tdev_info(card->dev, \"TR10RS1: registered 3.5mm HP jack on SUS GPIO 27\\n\");\n"
        "\t\t}\n"
        "\t}"
    )
    assert jack_old in s5, "bytcr_rt5640.c jack init needle not found"
    s5 = s5.replace(jack_old, jack_new, 1)
    open(p5, "w", encoding="utf-8", newline="\n").write(s5)
    print("Patched sound/soc/intel/boards/bytcr_rt5640.c for TR10RS1 SSP0-AIF1 + SUS GPIO 27 jack")

# 6) USB Device DWC3 PCI (8086:0f37 + TI TUSB1210 ULPI PHY): force USB 2.0 high-speed & disable SUSPHY
p6 = "drivers/usb/dwc3/dwc3-pci.c"
s6 = open(p6, "r", encoding="utf-8").read()
if "TR10RS1_BYT_DWC3_HS" not in s6:
    dwc_old = (
        "static const struct property_entry dwc3_pci_intel_properties[] = {\n"
        "\tPROPERTY_ENTRY_STRING(\"dr_mode\", \"peripheral\"),\n"
        "\tPROPERTY_ENTRY_BOOL(\"linux,sysdev_is_parent\"),\n"
        "\t{}\n"
        "};"
    )
    dwc_new = (
        "/* TR10RS1_BYT_DWC3_HS: Bay Trail DWC3 + TI TUSB1210 ULPI PHY */\n"
        "static const struct property_entry dwc3_pci_intel_properties[] = {\n"
        "\tPROPERTY_ENTRY_STRING(\"dr_mode\", \"peripheral\"),\n"
        "\tPROPERTY_ENTRY_STRING(\"maximum-speed\", \"high-speed\"),\n"
        "\tPROPERTY_ENTRY_BOOL(\"snps,dis_u2_susphy_quirk\"),\n"
        "\tPROPERTY_ENTRY_BOOL(\"snps,dis_u3_susphy_quirk\"),\n"
        "\tPROPERTY_ENTRY_BOOL(\"linux,sysdev_is_parent\"),\n"
        "\t{}\n"
        "};"
    )
    assert dwc_old in s6, "dwc3-pci.c dwc3_pci_intel_properties needle not found"
    s6 = s6.replace(dwc_old, dwc_new, 1)
    open(p6, "w", encoding="utf-8", newline="\n").write(s6)
    print("Patched drivers/usb/dwc3/dwc3-pci.c for Bay Trail ULPI high-speed & dis_u2_susphy")

# 7) Wi-Fi RTL8723BS stability: disable aggressive IPS / LPS power-save defaults that drop WLAN
p7 = "drivers/staging/rtl8723bs/os_dep/os_intfs.c"
s7 = open(p7, "r", encoding="utf-8").read()
if "rtw_ips_mode = IPS_NONE" not in s7:
    repls = [
        ("static int rtw_power_mgnt = 1;", "static int rtw_power_mgnt = 0;"),
        ("static int rtw_ips_mode = IPS_NORMAL;", "static int rtw_ips_mode = IPS_NONE;"),
        ("static int rtw_smart_ps = 2;", "static int rtw_smart_ps = 0;"),
        ("static int rtw_hwpwrp_detect = 1;", "static int rtw_hwpwrp_detect = 0;"),
    ]
    for old, new in repls:
        assert old in s7, f"os_intfs.c needle not found: {old}"
        s7 = s7.replace(old, new, 1)
    open(p7, "w", encoding="utf-8", newline="\n").write(s7)
    print("Patched drivers/staging/rtl8723bs/os_dep/os_intfs.c to disable IPS/LPS drops")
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
