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
USE_CCACHE="${USE_CCACHE:-1}"
if [ "$USE_CCACHE" = "1" ] && command -v ccache >/dev/null 2>&1; then
  CC_WRAPPER="ccache $CC_BIN"
else
  CC_WRAPPER="$CC_BIN"
fi
echo "[2/5] Configuring Android-x86 4.19 x86_64 + TR10RS1 Go fragment (CC=$CC_WRAPPER)..."
pushd "$LINUX_DIR" >/dev/null
make ARCH=x86_64 CC="$CC_WRAPPER" HOSTCC="$CC_BIN" android-x86_64_defconfig
./scripts/kconfig/merge_config.sh -m .config "$ROOT_DIR/kernel/tr10rs1_81go.fragment"
make ARCH=x86_64 CC="$CC_WRAPPER" HOSTCC="$CC_BIN" olddefconfig

echo "=== Verifying critical built-in kernel options ==="
grep -E "^CONFIG_(64BIT|IA32_EMULATION|EFI_STUB|FB_EFI|DRM_I915|PWM_LPSS|BACKLIGHT_PWM|SDCARD_FS|USB_DWC3|USB_DWC3_ULPI|USB_ULPI_BUS|PHY_TUSB1210|USB_CONFIGFS_UEVENT|USB_CONFIGFS_F_FS|ZSMALLOC|ZRAM|TOUCHSCREEN_GOODIX|ACPI_TABLE_UPGRADE|AXP288_FUEL_GAUGE)=" .config || true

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
    "\t\t/* TR10RS1_PROTECT_ALT_MUX_IRQ: exclude non-GPIO alt-func pins (e.g. SUS pin 35 USB_ULPI_DATA3)\n"
    "\t\t * from IRQ domain so bogus ACPI GpioInt (BMA250E:00) never enables BYT_GLITCH_FILTER_EN on ULPI */\n"
    "\t\tif ((value & BYT_DIRECT_IRQ_EN) ||\n"
    "\t\t    ((value & BYT_PIN_MUX) != byt_get_gpio_mux(vg, pin))) {\n"
    "\t\t\tclear_bit(i, gc->irq.valid_mask);"
)
if "TR10RS1_PROTECT_ALT_MUX_IRQ" not in s2:
    assert old_irq_excl in s2, "pinctrl-baytrail.c irq valid_mask needle not found"
    s2 = s2.replace(old_irq_excl, new_irq_excl, 1)

    unmask_old = (
        "\traw_spin_lock_irqsave(&vg->lock, flags);\n"
        "\tvalue = readl(reg);\n\n"
        "\tswitch (irqd_get_trigger_type(d)) {"
    )
    unmask_new = (
        "\traw_spin_lock_irqsave(&vg->lock, flags);\n"
        "\tvalue = readl(reg);\n"
        "\tif ((value & BYT_PIN_MUX) != byt_get_gpio_mux(vg, offset)) {\n"
        "\t\traw_spin_unlock_irqrestore(&vg->lock, flags);\n"
        "\t\treturn;\n"
        "\t}\n\n"
        "\tswitch (irqd_get_trigger_type(d)) {"
    )
    assert unmask_old in s2, "pinctrl-baytrail.c byt_irq_unmask needle not found"
    s2 = s2.replace(unmask_old, unmask_new, 1)

    type_old = (
        "\traw_spin_lock_irqsave(&vg->lock, flags);\n"
        "\tvalue = readl(reg);\n\n"
        "\tWARN(value & BYT_DIRECT_IRQ_EN,"
    )
    type_new = (
        "\traw_spin_lock_irqsave(&vg->lock, flags);\n"
        "\tvalue = readl(reg);\n"
        "\tif ((value & BYT_PIN_MUX) != byt_get_gpio_mux(vg, offset)) {\n"
        "\t\traw_spin_unlock_irqrestore(&vg->lock, flags);\n"
        "\t\tdev_warn_once(&vg->pdev->dev,\n"
        "\t\t\t      \"TR10RS1: refusing IRQ on non-GPIO alt-mux pin %u (conf0=0x%08x)\\n\",\n"
        "\t\t\t      offset, value);\n"
        "\t\treturn -EINVAL;\n"
        "\t}\n\n"
        "\tWARN(value & BYT_DIRECT_IRQ_EN,"
    )
    assert type_old in s2, "pinctrl-baytrail.c byt_irq_type needle not found"
    s2 = s2.replace(type_old, type_new, 1)
    open(p2, "w", encoding="utf-8", newline="\n").write(s2)
    print("Patched pinctrl-baytrail.c for Goodix SUS GPIO 3, SIO_PWM0 mux:1 & alt-mux ULPI IRQ protection")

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

# 6) USB Peripheral DWC3 PCI (8086:0f37 + TI TUSB1210 ULPI PHY):
#    - Fix swapped platform_bytcr_gpios (INT33FC:00 pin 54 = cs, INT33FC:02 pin 14 = reset; upstream 62e3f0afe246)
#    - Keep dr_mode="peripheral" (TR10RS1 OTG Host uses 0000:00:14.0 xhci_hcd via SUS GPIO 1 = 0, proven live on 6.0)
#    - Force USB 2.0 high-speed, disable SUSPHY, and re-enable Bay Trail ULPI refclock on resume
p6 = "drivers/usb/dwc3/dwc3-pci.c"
s6 = open(p6, "r", encoding="utf-8").read()
if "TR10RS1_BYT_DWC3_ULPI" not in s6:
    gpio_old = (
        "\t\tGPIO_LOOKUP(\"INT33FC:00\", 54, \"reset\", GPIO_ACTIVE_HIGH),\n"
        "\t\tGPIO_LOOKUP(\"INT33FC:02\", 14, \"cs\", GPIO_ACTIVE_HIGH),"
    )
    gpio_new = (
        "\t\tGPIO_LOOKUP(\"INT33FC:00\", 54, \"cs\", GPIO_ACTIVE_HIGH),\n"
        "\t\tGPIO_LOOKUP(\"INT33FC:02\", 14, \"reset\", GPIO_ACTIVE_HIGH),"
    )
    assert gpio_old in s6, "dwc3-pci.c platform_bytcr_gpios needle not found"
    s6 = s6.replace(gpio_old, gpio_new, 1)

    dwc_old = (
        "static const struct property_entry dwc3_pci_intel_properties[] = {\n"
        "\tPROPERTY_ENTRY_STRING(\"dr_mode\", \"peripheral\"),\n"
        "\tPROPERTY_ENTRY_BOOL(\"linux,sysdev_is_parent\"),\n"
        "\t{}\n"
        "};"
    )
    dwc_new = (
        "/* TR10RS1_BYT_DWC3_ULPI: Bay Trail DWC3 + TI TUSB1210 ULPI PHY (USB 2.0 peripheral for PC ADB/MTP) */\n"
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

    dwc_res_old = (
        "static int dwc3_pci_resume(struct device *dev)\n"
        "{\n"
        "\tstruct dwc3_pci\t\t*dwc = dev_get_drvdata(dev);\n\n"
        "\treturn dwc3_pci_dsm(dwc, PCI_INTEL_BXT_STATE_D0);\n"
        "}"
    )
    dwc_res_new = (
        "static int dwc3_pci_resume(struct device *dev)\n"
        "{\n"
        "\tstruct dwc3_pci\t\t*dwc = dev_get_drvdata(dev);\n\n"
        "\tif (dwc->pci->vendor == PCI_VENDOR_ID_INTEL &&\n"
        "\t    dwc->pci->device == PCI_DEVICE_ID_INTEL_BYT)\n"
        "\t\tdwc3_byt_enable_ulpi_refclock(dwc->pci);\n\n"
        "\treturn dwc3_pci_dsm(dwc, PCI_INTEL_BXT_STATE_D0);\n"
        "}"
    )
    assert dwc_res_old in s6, "dwc3-pci.c dwc3_pci_resume needle not found"
    s6 = s6.replace(dwc_res_old, dwc_res_new, 1)
    open(p6, "w", encoding="utf-8", newline="\n").write(s6)
    print("Patched drivers/usb/dwc3/dwc3-pci.c for Bay Trail peripheral ULPI HS & resume refclk")

# 7) Wi-Fi RTL8723BS stability: disable IPS / LPS / 1T1R antenna diversity / internal roaming,
#    fix post-suspend fake netif_carrier_on so wpa_supplicant auto-reconnects cleanly, and block cfg80211 PS/LPS_Enter
p7 = "drivers/staging/rtl8723bs/os_dep/os_intfs.c"
s7 = open(p7, "r", encoding="utf-8").read()
if "TR10RS1_WIFI_RESUME_FIX" not in s7:
    repls = [
        ("static int rtw_power_mgnt = 1;", "static int rtw_power_mgnt = 0;"),
        ("static int rtw_ips_mode = IPS_NORMAL;", "static int rtw_ips_mode = IPS_NONE;"),
        ("static int rtw_smart_ps = 2;", "static int rtw_smart_ps = 0;"),
        ("static int rtw_antdiv_cfg = 1;", "static int rtw_antdiv_cfg = 0;"),
        ("static int rtw_hwpdn_mode = 2;", "static int rtw_hwpdn_mode = 0;"),
        ("static int rtw_hwpwrp_detect = 1;", "static int rtw_hwpwrp_detect = 0;"),
        ("static uint rtw_max_roaming_times = 2;", "static uint rtw_max_roaming_times = 0;"),
        (
            "\tnetif_device_attach(pnetdev);\n\tnetif_carrier_on(pnetdev);",
            "\t/* TR10RS1_WIFI_RESUME_FIX: do not fake carrier_on after suspend disassoc; notify wpa_supplicant */\n"
            "\tnetif_device_attach(pnetdev);\n"
            "\tnetif_carrier_off(pnetdev);\n"
            "\trtw_indicate_disconnect(padapter);",
        ),
    ]
    for old, new in repls:
        assert old in s7, f"os_intfs.c needle not found: {old}"
        s7 = s7.replace(old, new, 1)
    open(p7, "w", encoding="utf-8", newline="\n").write(s7)
    print("Patched drivers/staging/rtl8723bs/os_dep/os_intfs.c (no IPS/LPS/antdiv/roam + clean resume reconnect)")

p7b = "drivers/staging/rtl8723bs/os_dep/ioctl_cfg80211.c"
s7b = open(p7b, "r", encoding="utf-8").read()
if "TR10RS1_NO_CFG80211_PS" not in s7b:
    ps_old = (
        "\trtw_wdev_priv->power_mgmt = enabled;\n\n"
        "\tif (!enabled)\n"
        "\t\tLPS_Leave(padapter, \"CFG80211_PWRMGMT\");"
    )
    ps_new = (
        "\t/* TR10RS1_NO_CFG80211_PS: prevent wpa_supplicant from re-enabling 802.11 PS */\n"
        "\trtw_wdev_priv->power_mgmt = false;\n"
        "\tLPS_Leave(padapter, \"CFG80211_PWRMGMT\");"
    )
    assert ps_old in s7b, "ioctl_cfg80211.c cfg80211_rtw_set_power_mgmt needle not found"
    s7b = s7b.replace(ps_old, ps_new, 1)
    open(p7b, "w", encoding="utf-8", newline="\n").write(s7b)
    print("Patched drivers/staging/rtl8723bs/os_dep/ioctl_cfg80211.c to keep power_mgmt=false")

p7c = "drivers/staging/rtl8723bs/core/rtw_pwrctrl.c"
s7c = open(p7c, "r", encoding="utf-8").read()
if "TR10RS1_NO_LPS_ENTER" not in s7c:
    lps_old = (
        "\tif (rtw_btcoex_IsBtControlLps(padapter) == true)\n"
        "\t\treturn;"
    )
    lps_new = (
        "\t/* TR10RS1_NO_LPS_ENTER: disable FW LPS mode 2 (causes 20KB/s throttle & drops) */\n"
        "\treturn;\n"
        "\tif (rtw_btcoex_IsBtControlLps(padapter) == true)\n"
        "\t\treturn;"
    )
    assert lps_old in s7c, "rtw_pwrctrl.c LPS_Enter needle not found"
    s7c = s7c.replace(lps_old, lps_new, 1)
    open(p7c, "w", encoding="utf-8", newline="\n").write(s7c)
    print("Patched drivers/staging/rtl8723bs/core/rtw_pwrctrl.c to bypass LPS_Enter")

# 8) TR10RS1 Micro-USB Dual-Role (PC Device on DWC3 + OTG Host on 0000:00:14.0 xhci_hcd) in extcon-axp288.c:
#    Hardware proven LIVE on stock Android 6.0:
#    - SUS GPIO 1  (INT33FC:02 pin 1):  D+/D- physical analog MUX (0=xHCI 00:14.0 + PMIC BC1.2, 1=DWC3 00:16.0/TUSB1210)
#    - SUS GPIO 18 (INT33FC:02 pin 18): OTG ID pin (1=Device/idle, 0=OTG Host/Micro-USB keyboard)
#    - NCORE GPIO 15 (INT33FC:01 pin 15): 5V OTG VBUS boost enable (0=OFF, 1=ON)
#    - AXP288 reg 0x30 bit 7 (AXP20X_VBUS_IPSOUT_MGMT): disable VBUS->IPSOUT path while driving 5V OTG boost
#    - Safety belt: non-EPROBE_DEFER GPIO errors only warn & disable OTG, NEVER breaking AXP288 charging/PC USB!
p8 = "drivers/extcon/extcon-axp288.c"
s8 = open(p8, "r", encoding="utf-8").read()
if "TR10RS1_USB_OTG_HOST" not in s8:
    inc8_old = "#include <linux/workqueue.h>\n"
    inc8_new = (
        "#include <linux/workqueue.h>\n"
        "#include <linux/gpio/consumer.h>\n"
        "#include <linux/gpio/machine.h>\n"
        "#include <linux/dmi.h>\n"
        "#include <linux/delay.h>\n"
    )
    assert inc8_old in s8, "extcon-axp288.c workqueue.h needle not found"
    s8 = s8.replace(inc8_old, inc8_new, 1)

    cab8_old = (
        "\tEXTCON_USB,\n"
        "\tEXTCON_NONE,"
    )
    cab8_new = (
        "\tEXTCON_USB,\n"
        "\tEXTCON_USB_HOST,\n"
        "\tEXTCON_NONE,"
    )
    assert cab8_old in s8, "extcon-axp288.c cables needle not found"
    s8 = s8.replace(cab8_old, cab8_new, 1)

    st8_old = (
        "\tunsigned int previous_cable;\n"
        "\tbool vbus_attach;\n"
        "};"
    )
    st8_new = (
        "\tunsigned int previous_cable;\n"
        "\tbool vbus_attach;\n"
        "\t/* TR10RS1_USB_OTG_HOST: SUS1 D+/D- mux, SUS18 ID pin, NCORE15 5V VBUS boost */\n"
        "\tstruct gpio_desc *otg_mux;\n"
        "\tstruct gpio_desc *otg_id;\n"
        "\tstruct gpio_desc *otg_vbus;\n"
        "\tint otg_id_irq;\n"
        "\tbool otg_host_active;\n"
        "\tstruct delayed_work mux_check_work;\n"
        "\tstruct delayed_work otg_id_work;\n"
        "};\n\n"
        "static struct gpiod_lookup_table tr10rs1_usb_mux_gpio_table = {\n"
        "\t.dev_id = \"axp288_extcon\",\n"
        "\t.table = {\n"
        "\t\tGPIO_LOOKUP(\"INT33FC:02\", 1, \"otg-mux\", GPIO_ACTIVE_HIGH),\n"
        "\t\tGPIO_LOOKUP(\"INT33FC:02\", 18, \"otg-id\", GPIO_ACTIVE_HIGH),\n"
        "\t\tGPIO_LOOKUP(\"INT33FC:01\", 15, \"otg-vbus\", GPIO_ACTIVE_HIGH),\n"
        "\t\t{}\n"
        "\t},\n"
        "};\n"
        "static bool tr10rs1_usb_mux_table_added;"
    )
    assert st8_old in s8, "extcon-axp288.c struct info needle not found"
    s8 = s8.replace(st8_old, st8_new, 1)

    guard8_old = (
        "\tbool vbus_attach = false;\n\n"
        "\tvbus_attach = axp288_get_vbus_attach(info);"
    )
    guard8_new = (
        "\tbool vbus_attach = false;\n\n"
        "\tif (info->otg_host_active)\n"
        "\t\treturn 0;\n\n"
        "\tvbus_attach = axp288_get_vbus_attach(info);"
    )
    assert guard8_old in s8, "extcon-axp288.c chrg_det guard needle not found"
    s8 = s8.replace(guard8_old, guard8_new, 1)

    evt8_old = (
        "\tif (vbus_attach) {\n"
        "\t\textcon_set_state_sync(info->edev, cable, vbus_attach);\n"
        "\t\tif (cable == EXTCON_CHG_USB_SDP)\n"
        "\t\t\textcon_set_state_sync(info->edev, EXTCON_USB,\n"
        "\t\t\t\t\t\tvbus_attach);\n\n"
        "\t\tinfo->previous_cable = cable;\n"
        "\t}"
    )
    evt8_new = (
        "\tif (vbus_attach) {\n"
        "\t\textcon_set_state_sync(info->edev, cable, vbus_attach);\n"
        "\t\tif (cable == EXTCON_CHG_USB_SDP)\n"
        "\t\t\textcon_set_state_sync(info->edev, EXTCON_USB,\n"
        "\t\t\t\t\t\tvbus_attach);\n\n"
        "\t\tinfo->previous_cable = cable;\n"
        "\t}\n\n"
        "\tif (info->otg_mux && !info->otg_host_active) {\n"
        "\t\tif (!vbus_attach) {\n"
        "\t\t\tgpiod_set_value_cansleep(info->otg_mux, 0);\n"
        "\t\t\tpm_relax(info->dev);\n"
        "\t\t\tdev_info(info->dev, \"TR10RS1: USB detached, MUX (SUS pin 1) -> PMIC (0)\\n\");\n"
        "\t\t} else if (cable == EXTCON_CHG_USB_SDP || cable == EXTCON_CHG_USB_CDP) {\n"
        "\t\t\tgpiod_set_value_cansleep(info->otg_mux, 1);\n"
        "\t\t\tpm_stay_awake(info->dev);\n"
        "\t\t\tdev_info(info->dev, \"TR10RS1: USB %s attached, MUX (SUS pin 1) -> DWC3 (1), stay_awake\\n\",\n"
        "\t\t\t\t cable == EXTCON_CHG_USB_CDP ? \"CDP\" : \"SDP\");\n"
        "\t\t} else {\n"
        "\t\t\tgpiod_set_value_cansleep(info->otg_mux, 0);\n"
        "\t\t\tpm_relax(info->dev);\n"
        "\t\t}\n"
        "\t}"
    )
    assert evt8_old in s8, "extcon-axp288.c handle_chrg_det_event needle not found"
    s8 = s8.replace(evt8_old, evt8_new, 1)

    put8_old = (
        "static void axp288_put_role_sw(void *data)\n"
        "{"
    )
    put8_new = (
        "static void axp288_otg_id_update(struct axp288_extcon_info *info)\n"
        "{\n"
        "\tint id_val;\n\n"
        "\tif (!info->otg_id)\n"
        "\t\treturn;\n\n"
        "\tid_val = gpiod_get_value_cansleep(info->otg_id);\n"
        "\tif (id_val < 0)\n"
        "\t\treturn;\n\n"
        "\tif (id_val == 0) {\n"
        "\t\tif (!info->otg_host_active) {\n"
        "\t\t\tinfo->otg_host_active = true;\n"
        "\t\t\tif (info->previous_cable != EXTCON_NONE) {\n"
        "\t\t\t\textcon_set_state_sync(info->edev, info->previous_cable, false);\n"
        "\t\t\t\textcon_set_state_sync(info->edev, EXTCON_USB, false);\n"
        "\t\t\t\tinfo->previous_cable = EXTCON_NONE;\n"
        "\t\t\t}\n"
        "\t\t\tpm_relax(info->dev);\n"
        "\t\t\t/* Disable AXP288 VBUS->IPSOUT path BEFORE turning on 5V OTG boost */\n"
        "\t\t\tregmap_update_bits(info->regmap, AXP20X_VBUS_IPSOUT_MGMT, BIT(7), BIT(7));\n"
        "\t\t\t/* SUS GPIO 1 = 0 routes Micro-USB D+/D- to 0000:00:14.0 xhci_hcd (proven live on 6.0) */\n"
        "\t\t\tif (info->otg_mux)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->otg_mux, 0);\n"
        "\t\t\tif (info->otg_vbus)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->otg_vbus, 1);\n"
        "\t\t\tusleep_range(15000, 20000);\n"
        "\t\t\textcon_set_state_sync(info->edev, EXTCON_USB_HOST, true);\n"
        "\t\t\tdev_info(info->dev, \"TR10RS1: OTG Host attached (SUS18=0) -> IPSOUT off, MUX=0 (xHCI), 5V VBUS ON\\n\");\n"
        "\t\t} else {\n"
        "\t\t\tregmap_update_bits(info->regmap, AXP20X_VBUS_IPSOUT_MGMT, BIT(7), BIT(7));\n"
        "\t\t\tif (info->otg_mux)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->otg_mux, 0);\n"
        "\t\t\tif (info->otg_vbus)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->otg_vbus, 1);\n"
        "\t\t}\n"
        "\t} else if (info->otg_host_active) {\n"
        "\t\textcon_set_state_sync(info->edev, EXTCON_USB_HOST, false);\n"
        "\t\tif (info->otg_vbus)\n"
        "\t\t\tgpiod_set_value_cansleep(info->otg_vbus, 0);\n"
        "\t\tmsleep(50);\n"
        "\t\tregmap_update_bits(info->regmap, AXP20X_VBUS_IPSOUT_MGMT, BIT(7), 0);\n"
        "\t\tinfo->otg_host_active = false;\n"
        "\t\tif (info->otg_mux)\n"
        "\t\t\tgpiod_set_value_cansleep(info->otg_mux, 0);\n"
        "\t\tdev_info(info->dev, \"TR10RS1: OTG Host detached (SUS18=1) -> 5V VBUS OFF, IPSOUT on, Device mode\\n\");\n"
        "\t\tschedule_delayed_work(&info->mux_check_work, msecs_to_jiffies(300));\n"
        "\t}\n"
        "}\n\n"
        "static void axp288_otg_id_work(struct work_struct *work)\n"
        "{\n"
        "\tstruct axp288_extcon_info *info =\n"
        "\t\tcontainer_of(work, struct axp288_extcon_info, otg_id_work.work);\n\n"
        "\taxp288_otg_id_update(info);\n"
        "}\n\n"
        "static irqreturn_t axp288_otg_id_isr(int irq, void *data)\n"
        "{\n"
        "\tstruct axp288_extcon_info *info = data;\n\n"
        "\tmod_delayed_work(system_long_wq, &info->otg_id_work,\n"
        "\t\t\t msecs_to_jiffies(50));\n"
        "\treturn IRQ_HANDLED;\n"
        "}\n\n"
        "static void axp288_mux_check_work(struct work_struct *work)\n"
        "{\n"
        "\tstruct axp288_extcon_info *info =\n"
        "\t\tcontainer_of(work, struct axp288_extcon_info, mux_check_work.work);\n\n"
        "\tif (info->otg_host_active)\n"
        "\t\treturn;\n"
        "\tif (axp288_get_vbus_attach(info) && info->previous_cable == EXTCON_NONE)\n"
        "\t\taxp288_handle_chrg_det_event(info);\n"
        "}\n\n"
        "static void axp288_cancel_mux_work(void *data)\n"
        "{\n"
        "\tstruct axp288_extcon_info *info = data;\n\n"
        "\tcancel_delayed_work_sync(&info->mux_check_work);\n"
        "\tcancel_delayed_work_sync(&info->otg_id_work);\n"
        "\tif (info->otg_vbus)\n"
        "\t\tgpiod_set_value_cansleep(info->otg_vbus, 0);\n"
        "}\n\n"
        "static void axp288_put_role_sw(void *data)\n"
        "{"
    )
    assert put8_old in s8, "extcon-axp288.c put_role_sw needle not found"
    s8 = s8.replace(put8_old, put8_new, 1)

    prb8_old = (
        "\tinfo->vbus_attach = axp288_get_vbus_attach(info);\n\n"
        "\taxp288_extcon_log_rsi(info);"
    )
    prb8_new = (
        "\tINIT_DELAYED_WORK(&info->mux_check_work, axp288_mux_check_work);\n"
        "\tINIT_DELAYED_WORK(&info->otg_id_work, axp288_otg_id_work);\n"
        "\tret = devm_add_action_or_reset(dev, axp288_cancel_mux_work, info);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\tif (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\tif (!tr10rs1_usb_mux_table_added) {\n"
        "\t\t\tgpiod_add_lookup_table(&tr10rs1_usb_mux_gpio_table);\n"
        "\t\t\ttr10rs1_usb_mux_table_added = true;\n"
        "\t\t}\n"
        "\t\tinfo->otg_mux = devm_gpiod_get_optional(dev, \"otg-mux\", GPIOD_OUT_LOW);\n"
        "\t\tif (IS_ERR(info->otg_mux)) {\n"
        "\t\t\tif (PTR_ERR(info->otg_mux) == -EPROBE_DEFER)\n"
        "\t\t\t\treturn -EPROBE_DEFER;\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: otg-mux (SUS1) unavailable (%ld), continuing\\n\", PTR_ERR(info->otg_mux));\n"
        "\t\t\tinfo->otg_mux = NULL;\n"
        "\t\t}\n"
        "\t\tinfo->otg_id = devm_gpiod_get_optional(dev, \"otg-id\", GPIOD_IN);\n"
        "\t\tif (IS_ERR(info->otg_id)) {\n"
        "\t\t\tif (PTR_ERR(info->otg_id) == -EPROBE_DEFER)\n"
        "\t\t\t\treturn -EPROBE_DEFER;\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: otg-id (SUS18) unavailable (%ld), continuing without OTG Host\\n\", PTR_ERR(info->otg_id));\n"
        "\t\t\tinfo->otg_id = NULL;\n"
        "\t\t}\n"
        "\t\tinfo->otg_vbus = devm_gpiod_get_optional(dev, \"otg-vbus\", GPIOD_OUT_LOW);\n"
        "\t\tif (IS_ERR(info->otg_vbus)) {\n"
        "\t\t\tif (PTR_ERR(info->otg_vbus) == -EPROBE_DEFER)\n"
        "\t\t\t\treturn -EPROBE_DEFER;\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: otg-vbus (NCORE15) unavailable (%ld), continuing without 5V boost\\n\", PTR_ERR(info->otg_vbus));\n"
        "\t\t\tinfo->otg_vbus = NULL;\n"
        "\t\t}\n"
        "\t\tif (info->otg_mux) {\n"
        "\t\t\tdevice_init_wakeup(dev, true);\n"
        "\t\t\tdev_info(dev, \"TR10RS1: USB MUX (SUS1) ok, OTG ID (SUS18)=%s, 5V VBUS (NCORE15)=%s\\n\",\n"
        "\t\t\t\t info->otg_id ? \"ok\" : \"none\", info->otg_vbus ? \"ok\" : \"none\");\n"
        "\t\t}\n"
        "\t}\n\n"
        "\tinfo->vbus_attach = axp288_get_vbus_attach(info);\n\n"
        "\taxp288_extcon_log_rsi(info);"
    )
    assert prb8_old in s8, "extcon-axp288.c probe vbus_attach needle not found"
    s8 = s8.replace(prb8_old, prb8_new, 1)

    en8_old = (
        "\t/* Start charger cable type detection */\n"
        "\taxp288_extcon_enable(info);\n\n"
        "\treturn 0;"
    )
    en8_new = (
        "\tif (info->otg_id) {\n"
        "\t\tinfo->otg_id_irq = gpiod_to_irq(info->otg_id);\n"
        "\t\tif (info->otg_id_irq > 0) {\n"
        "\t\t\tret = devm_request_threaded_irq(dev, info->otg_id_irq,\n"
        "\t\t\t\t\tNULL, axp288_otg_id_isr,\n"
        "\t\t\t\t\tIRQF_TRIGGER_RISING | IRQF_TRIGGER_FALLING | IRQF_ONESHOT,\n"
        "\t\t\t\t\t\"tr10rs1-otg-id\", info);\n"
        "\t\t\tif (ret)\n"
        "\t\t\t\tdev_warn(dev, \"TR10RS1: OTG ID IRQ %d failed: %d\\n\", info->otg_id_irq, ret);\n"
        "\t\t}\n"
        "\t\taxp288_otg_id_update(info);\n"
        "\t}\n\n"
        "\t/* Start charger cable type detection */\n"
        "\taxp288_extcon_enable(info);\n"
        "\tif (info->otg_mux && !info->otg_host_active)\n"
        "\t\tschedule_delayed_work(&info->mux_check_work, msecs_to_jiffies(1500));\n\n"
        "\treturn 0;"
    )
    assert en8_old in s8, "extcon-axp288.c probe enable needle not found"
    s8 = s8.replace(en8_old, en8_new, 1)

    drv8_old = (
        "static struct platform_driver axp288_extcon_driver = {\n"
        "\t.probe = axp288_extcon_probe,\n"
        "\t.id_table = axp288_extcon_table,\n"
        "\t.driver = {\n"
        "\t\t.name = \"axp288_extcon\",\n"
        "\t},\n"
        "};"
    )
    drv8_new = (
        "static int __maybe_unused axp288_extcon_resume(struct device *dev)\n"
        "{\n"
        "\tstruct axp288_extcon_info *info = dev_get_drvdata(dev);\n\n"
        "\tif (info && info->otg_id)\n"
        "\t\tmod_delayed_work(system_long_wq, &info->otg_id_work, msecs_to_jiffies(100));\n"
        "\tif (info && info->otg_mux && !info->otg_host_active) {\n"
        "\t\tinfo->previous_cable = EXTCON_NONE;\n"
        "\t\tschedule_delayed_work(&info->mux_check_work, msecs_to_jiffies(300));\n"
        "\t}\n"
        "\treturn 0;\n"
        "}\n\n"
        "static SIMPLE_DEV_PM_OPS(axp288_extcon_pm_ops, NULL, axp288_extcon_resume);\n\n"
        "static struct platform_driver axp288_extcon_driver = {\n"
        "\t.probe = axp288_extcon_probe,\n"
        "\t.id_table = axp288_extcon_table,\n"
        "\t.driver = {\n"
        "\t\t.name = \"axp288_extcon\",\n"
        "\t\t.pm = &axp288_extcon_pm_ops,\n"
        "\t},\n"
        "};"
    )
    assert drv8_old in s8, "extcon-axp288.c platform_driver needle not found"
    s8 = s8.replace(drv8_old, drv8_new, 1)
    open(p8, "w", encoding="utf-8", newline="\n").write(s8)
    print("Patched drivers/extcon/extcon-axp288.c for TR10RS1 USB MUX + OTG Host (SUS18 ID + NCORE15 5V VBUS)")

# 9) TI TUSB1210 ULPI PHY:
#    - Fix upstream 4.19 uninitialized stack variable 'val' corrupting reg 0x80 (DP/DM polarity)
#    - Apply TR10RS1 factory eye diagram tuning (0x6f) confirmed from Android 6.0 vmlinux
#    - Keep PHY reset/cs asserted across s2idle suspend on TR10RS1 so dwc3_core_soft_reset() on resume
#      always has a live 60 MHz ULPI clock (prevents USB dying after auto-suspend!)
p9 = "drivers/phy/ti/phy-tusb1210.c"
s9 = open(p9, "r", encoding="utf-8").read()
if "TR10RS1_TUSB1210_INIT_VAL" not in s9:
    inc9_old = "#include <linux/phy/ulpi_phy.h>\n"
    inc9_new = (
        "#include <linux/phy/ulpi_phy.h>\n"
        "#include <linux/delay.h>\n"
        "#include <linux/dmi.h>\n"
    )
    assert inc9_old in s9, "phy-tusb1210.c ulpi_phy.h needle not found"
    s9 = s9.replace(inc9_old, inc9_new, 1)

    st9_old = "\tu8 vendor_specific2;\n};"
    st9_new = "\tu8 vendor_specific2;\n\tbool is_tr10rs1;\n};"
    assert st9_old in s9, "phy-tusb1210.c struct tusb1210 needle not found"
    s9 = s9.replace(st9_old, st9_new, 1)

    pwr9_old = (
        "\tgpiod_set_value_cansleep(tusb->gpio_reset, 1);\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_cs, 1);\n\n"
        "\t/* Restore the optional eye diagram optimization value */"
    )
    pwr9_new = (
        "\tgpiod_set_value_cansleep(tusb->gpio_reset, 1);\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_cs, 1);\n"
        "\tif (tusb->is_tr10rs1)\n"
        "\t\tusleep_range(5000, 10000);\n\n"
        "\t/* Restore the optional eye diagram optimization value */"
    )
    assert pwr9_old in s9, "phy-tusb1210.c tusb1210_power_on needle not found"
    s9 = s9.replace(pwr9_old, pwr9_new, 1)

    off9_old = (
        "static int tusb1210_power_off(struct phy *phy)\n"
        "{\n"
        "\tstruct tusb1210 *tusb = phy_get_drvdata(phy);\n\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_reset, 0);\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_cs, 0);\n\n"
        "\treturn 0;\n"
        "}"
    )
    off9_new = (
        "static int tusb1210_power_off(struct phy *phy)\n"
        "{\n"
        "\tstruct tusb1210 *tusb = phy_get_drvdata(phy);\n\n"
        "\tif (tusb->is_tr10rs1)\n"
        "\t\treturn 0;\n\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_reset, 0);\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_cs, 0);\n\n"
        "\treturn 0;\n"
        "}"
    )
    assert off9_old in s9, "phy-tusb1210.c tusb1210_power_off needle not found"
    s9 = s9.replace(off9_old, off9_new, 1)

    tusb_old = (
        "\tstruct tusb1210 *tusb;\n"
        "\tu8 val, reg;\n"
    )
    tusb_new = (
        "\tstruct tusb1210 *tusb;\n"
        "\tu8 val = 0, reg = 0; /* TR10RS1_TUSB1210_INIT_VAL */\n"
    )
    assert tusb_old in s9, "phy-tusb1210.c val decl needle not found"
    s9 = s9.replace(tusb_old, tusb_new, 1)

    tusb_props_old = (
        "\t/* High speed output drive strength configuration */\n"
        "\tdevice_property_read_u8(&ulpi->dev, \"ihstx\", &val);\n"
        "\treg = val << TUSB1210_VENDOR_SPECIFIC2_IHSTX_SHIFT;\n\n"
        "\t/* High speed output impedance configuration */\n"
        "\tdevice_property_read_u8(&ulpi->dev, \"zhsdrv\", &val);\n"
        "\treg |= val << TUSB1210_VENDOR_SPECIFIC2_ZHSDRV_SHIFT;\n\n"
        "\t/* DP/DM swap control */\n"
        "\tdevice_property_read_u8(&ulpi->dev, \"datapolarity\", &val);\n"
        "\treg |= val << TUSB1210_VENDOR_SPECIFIC2_DP_SHIFT;"
    )
    tusb_props_new = (
        "\t/* High speed output drive strength configuration */\n"
        "\tif (!device_property_read_u8(&ulpi->dev, \"ihstx\", &val))\n"
        "\t\treg |= val << TUSB1210_VENDOR_SPECIFIC2_IHSTX_SHIFT;\n\n"
        "\t/* High speed output impedance configuration */\n"
        "\tif (!device_property_read_u8(&ulpi->dev, \"zhsdrv\", &val))\n"
        "\t\treg |= val << TUSB1210_VENDOR_SPECIFIC2_ZHSDRV_SHIFT;\n\n"
        "\t/* DP/DM swap control */\n"
        "\tif (!device_property_read_u8(&ulpi->dev, \"datapolarity\", &val))\n"
        "\t\treg |= val << TUSB1210_VENDOR_SPECIFIC2_DP_SHIFT;\n\n"
        "\tif (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\ttusb->is_tr10rs1 = true;\n"
        "\t\tif (!reg)\n"
        "\t\t\treg = 0x6f;\n"
        "\t}"
    )
    assert tusb_props_old in s9, "phy-tusb1210.c props needle not found"
    s9 = s9.replace(tusb_props_old, tusb_props_new, 1)
    open(p9, "w", encoding="utf-8", newline="\n").write(s9)
    print("Patched drivers/phy/ti/phy-tusb1210.c (init val=0 + 0x6f eye tuning + keep PHY alive on suspend)")

# 10) Bay Trail SDIO host (INT33BB / 80860F14:02): disable SDHCI_ACPI_RUNTIME_PM & MMC_CAP_POWER_OFF_CARD
#     so ACPI _PS3 never cuts GPO2.WFD3 (SUS GPIO 22) power to RTL8723BS Wi-Fi chip mid-session
p10 = "drivers/mmc/host/sdhci-acpi.c"
s10 = open(p10, "r", encoding="utf-8").read()
if "TR10RS1_SDIO_NO_PM" not in s10:
    sdio_old = (
        "static const struct sdhci_acpi_slot sdhci_acpi_slot_int_sdio = {\n"
        "\t.quirks  = SDHCI_QUIRK_BROKEN_CARD_DETECTION |\n"
        "\t\t   SDHCI_QUIRK_NO_ENDATTR_IN_NOPDESC,\n"
        "\t.quirks2 = SDHCI_QUIRK2_HOST_OFF_CARD_ON,\n"
        "\t.caps    = MMC_CAP_NONREMOVABLE | MMC_CAP_POWER_OFF_CARD |\n"
        "\t\t   MMC_CAP_WAIT_WHILE_BUSY,\n"
        "\t.flags   = SDHCI_ACPI_RUNTIME_PM,\n"
        "\t.pm_caps = MMC_PM_KEEP_POWER,"
    )
    sdio_new = (
        "/* TR10RS1_SDIO_NO_PM: keep RTL8723BS SDIO powered and clocked (no ACPI _PS3 power-off) */\n"
        "static const struct sdhci_acpi_slot sdhci_acpi_slot_int_sdio = {\n"
        "\t.quirks  = SDHCI_QUIRK_BROKEN_CARD_DETECTION |\n"
        "\t\t   SDHCI_QUIRK_NO_ENDATTR_IN_NOPDESC,\n"
        "\t.quirks2 = SDHCI_QUIRK2_HOST_OFF_CARD_ON,\n"
        "\t.caps    = MMC_CAP_NONREMOVABLE | MMC_CAP_WAIT_WHILE_BUSY,\n"
        "\t.pm_caps = MMC_PM_KEEP_POWER,"
    )
    assert sdio_old in s10, "sdhci-acpi.c sdhci_acpi_slot_int_sdio needle not found"
    s10 = s10.replace(sdio_old, sdio_new, 1)
    open(p10, "w", encoding="utf-8", newline="\n").write(s10)
    print("Patched drivers/mmc/host/sdhci-acpi.c to disable SDIO runtime PM / card power-off")

# 11) RTL8723BS SDIO suspend: request MMC_PM_KEEP_POWER so mmc_sdio_suspend() keeps the Wi-Fi card powered
#     across s2idle/suspend instead of resetting/powering off mmc1 (prevents 0-networks bug after sleep)
p11 = "drivers/staging/rtl8723bs/os_dep/sdio_intf.c"
s11 = open(p11, "r", encoding="utf-8").read()
if "TR10RS1_SDIO_KEEP_POWER" not in s11:
    susp_old = "\treturn rtw_suspend_common(padapter);\n}"
    susp_new = (
        "\t/* TR10RS1_SDIO_KEEP_POWER: keep SDIO card powered across s2idle/suspend */\n"
        "\tif (sdio_get_host_pm_caps(func) & MMC_PM_KEEP_POWER)\n"
        "\t\tsdio_set_host_pm_flags(func, MMC_PM_KEEP_POWER);\n"
        "\treturn rtw_suspend_common(padapter);\n}"
    )
    assert susp_old in s11, "sdio_intf.c rtw_sdio_suspend needle not found"
    s11 = s11.replace(susp_old, susp_new, 1)
    open(p11, "w", encoding="utf-8", newline="\n").write(s11)
    print("Patched drivers/staging/rtl8723bs/os_dep/sdio_intf.c for MMC_PM_KEEP_POWER on suspend")

# 12) AXP288 power button (axp20x-pek): enable wakeup on BOTH press (irq_dbf) and release (irq_dbr),
#     and stop swallowing AXP288_IRQ_POKN in resume_noirq so Android wakes the screen on the first Power tap!
p12 = "drivers/input/misc/axp20x-pek.c"
s12 = open(p12, "r", encoding="utf-8").read()
if "TR10RS1_ANDROID_PEK_WAKE" not in s12:
    wake_old = (
        "\tif (axp20x_pek->axp20x->variant == AXP288_ID)\n"
        "\t\tenable_irq_wake(axp20x_pek->irq_dbr);"
    )
    wake_new = (
        "\t/* TR10RS1_ANDROID_PEK_WAKE: wake SoC on Power press & release */\n"
        "\tif (axp20x_pek->axp20x->variant == AXP288_ID) {\n"
        "\t\tenable_irq_wake(axp20x_pek->irq_dbf);\n"
        "\t\tenable_irq_wake(axp20x_pek->irq_dbr);\n"
        "\t}"
    )
    assert wake_old in s12, "axp20x-pek.c enable_irq_wake needle not found"
    s12 = s12.replace(wake_old, wake_new, 1)

    clr_old = (
        "\tregmap_write(axp20x_pek->axp20x->regmap,\n"
        "\t\t     AXP20X_IRQ1_STATE + AXP288_IRQ_POKN / 8,\n"
        "\t\t     BIT(AXP288_IRQ_POKN % 8));"
    )
    clr_new = "\t/* Android requires KEY_POWER press+release to wake the display after s2idle */"
    assert clr_old in s12, "axp20x-pek.c resume_noirq POKN clear needle not found"
    s12 = s12.replace(clr_old, clr_new, 1)
    open(p12, "w", encoding="utf-8", newline="\n").write(s12)
    print("Patched drivers/input/misc/axp20x-pek.c for Android s2idle Power-button wake")

# 13) Intel iTCO watchdog: always halt TCO during suspend and reload/ping on resume
#     (prevents hardware TCO reboots during rapid sleep/wake cycles)
p13 = "drivers/watchdog/iTCO_wdt.c"
s13 = open(p13, "r", encoding="utf-8").read()
if "TR10RS1_TCO_PM_SAFE" not in s13:
    ns_old = "\treturn acpi_target_system_state() == ACPI_STATE_S0;"
    ns_new = "\treturn true; /* TR10RS1_TCO_PM_SAFE */"
    assert ns_old in s13, "iTCO_wdt.c need_suspend needle not found"
    s13 = s13.replace(ns_old, ns_new, 1)

    res_old = (
        "\tif (p->suspended)\n"
        "\t\tiTCO_wdt_start(&p->wddev);"
    )
    res_new = (
        "\tif (p->suspended) {\n"
        "\t\tiTCO_wdt_start(&p->wddev);\n"
        "\t\tiTCO_wdt_ping(&p->wddev);\n"
        "\t}"
    )
    assert res_old in s13, "iTCO_wdt.c resume_noirq needle not found"
    s13 = s13.replace(res_old, res_new, 1)
    open(p13, "w", encoding="utf-8", newline="\n").write(s13)
    print("Patched drivers/watchdog/iTCO_wdt.c for safe suspend/resume TCO reload")

# 14) Bosch BMA222E accelerometer (bmc150-accel-core.c):
#     When pinctrl-baytrail refuses the miswired ACPI IRQ on SUS pin 35 (USB_ULPI_DATA3) with -EINVAL,
#     fall back cleanly to polled IIO mode (data->irq = 0) instead of aborting probe so auto-rotation works!
p14 = "drivers/iio/accel/bmc150-accel-core.c"
s14 = open(p14, "r", encoding="utf-8").read()
if "TR10RS1_ACCEL_IRQ_FALLBACK" not in s14:
    acc_old = (
        "\tif (data->irq > 0) {\n"
        "\t\tret = devm_request_threaded_irq(\n"
        "\t\t\t\t\t\tdev, data->irq,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_handler,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_thread_handler,\n"
        "\t\t\t\t\t\tIRQF_TRIGGER_RISING,\n"
        "\t\t\t\t\t\tBMC150_ACCEL_IRQ_NAME,\n"
        "\t\t\t\t\t\tindio_dev);\n"
        "\t\tif (ret)\n"
        "\t\t\tgoto err_buffer_cleanup;"
    )
    acc_new = (
        "\tif (data->irq > 0) {\n"
        "\t\tret = devm_request_threaded_irq(\n"
        "\t\t\t\t\t\tdev, data->irq,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_handler,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_thread_handler,\n"
        "\t\t\t\t\t\tIRQF_TRIGGER_RISING,\n"
        "\t\t\t\t\t\tBMC150_ACCEL_IRQ_NAME,\n"
        "\t\t\t\t\t\tindio_dev);\n"
        "\t\tif (ret) {\n"
        "\t\t\t/* TR10RS1_ACCEL_IRQ_FALLBACK: keep BMA250E working in polled mode without touching ULPI pin */\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: accel IRQ %d unavailable (%d), using polled IIO mode\\n\",\n"
        "\t\t\t\t data->irq, ret);\n"
        "\t\t\tdata->irq = 0;\n"
        "\t\t}\n"
        "\t}\n"
        "\tif (data->irq > 0) {"
    )
    assert acc_old in s14, "bmc150-accel-core.c irq probe needle not found"
    s14 = s14.replace(acc_old, acc_new, 1)
    open(p14, "w", encoding="utf-8", newline="\n").write(s14)
    print("Patched drivers/iio/accel/bmc150-accel-core.c for polled IIO fallback (restores auto-rotation)")

# 15) ACPI GPIO events (drivers/gpio/gpiolib-acpi.c):
#     TR10RS1 DSDT _AEI registers bogus _E12 on INT33FC:02 pin 18 (SUS GPIO 18) for nonexistent I2C1BATC;
#     skip it so SUS GPIO 18 stays free for extcon-axp288 Micro-USB OTG ID detection (fixes -EBUSY on axp288_extcon!)
p15 = "drivers/gpio/gpiolib-acpi.c"
s15 = open(p15, "r", encoding="utf-8").read()
if "TR10RS1_SKIP_AEI_SUS18" not in s15:
    aei15_old = (
        "\thandle = ACPI_HANDLE(chip->parent);\n"
        "\tpin = agpio->pin_table[0];\n"
    )
    aei15_new = (
        "\thandle = ACPI_HANDLE(chip->parent);\n"
        "\tpin = agpio->pin_table[0];\n\n"
        "\t/* TR10RS1_SKIP_AEI_SUS18: DSDT _E12 on INT33FC:02 pin 18 is physically OTG ID */\n"
        "\tif (pin == 18 && chip->label && !strcmp(chip->label, \"INT33FC:02\") &&\n"
        "\t    dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\tdev_info(chip->parent,\n"
        "\t\t\t \"TR10RS1: skipping ACPI _AEI event on %s pin %d (OTG ID)\\n\",\n"
        "\t\t\t chip->label, pin);\n"
        "\t\treturn AE_OK;\n"
        "\t}\n"
    )
    assert aei15_old in s15, "gpiolib-acpi.c acpi_gpiochip_alloc_event needle not found"
    s15 = s15.replace(aei15_old, aei15_new, 1)
    open(p15, "w", encoding="utf-8", newline="\n").write(s15)
    print("Patched drivers/gpio/gpiolib-acpi.c to free TR10RS1 SUS GPIO 18 (OTG ID) from bogus DSDT _E12")

# 16) Intel Bay Trail UEFI bootloader control (drivers/firmware/efi/efibc.c):
#     TR10RS1 efilinux.efi reads LoaderEntryOneShot ("fastboot"/"recovery") on EFI warm reset (reboot=efi,warm);
#     always write LoaderEntryOneShot (do not let LoaderEntryRebootReason failure block it) & map "bootloader" -> "fastboot"
p16 = "drivers/firmware/efi/efibc.c"
s16 = open(p16, "r", encoding="utf-8").read()
if "TR10RS1_EFIBC_FASTBOOT" not in s16:
    efi_old = (
        "\tret = efibc_set_variable(\"LoaderEntryRebootReason\", reason);\n"
        "\tif (ret || !data)\n"
        "\t\treturn NOTIFY_DONE;\n\n"
        "\tefibc_set_variable(\"LoaderEntryOneShot\", (char *)data);"
    )
    efi_new = (
        "\t/* TR10RS1_EFIBC_FASTBOOT: always write LoaderEntryOneShot & map bootloader -> fastboot */\n"
        "\tret = efibc_set_variable(\"LoaderEntryRebootReason\", reason);\n"
        "\tif (!data)\n"
        "\t\treturn NOTIFY_DONE;\n\n"
        "\tif (!strcmp((const char *)data, \"bootloader\"))\n"
        "\t\tefibc_set_variable(\"LoaderEntryOneShot\", \"fastboot\");\n"
        "\telse\n"
        "\t\tefibc_set_variable(\"LoaderEntryOneShot\", (char *)data);"
    )
    assert efi_old in s16, "efibc.c LoaderEntryOneShot needle not found"
    s16 = s16.replace(efi_old, efi_new, 1)
    open(p16, "w", encoding="utf-8", newline="\n").write(s16)
    print("Patched drivers/firmware/efi/efibc.c to map bootloader -> fastboot for TR10RS1 Droidboot")
PY

echo "[3/5] Building bzImage and modules (ARCH=x86_64 with IA32_EMULATION)..."
make -j"$(nproc)" ARCH=x86_64 CC="$CC_WRAPPER" HOSTCC="$CC_BIN" bzImage modules
if [ "$USE_CCACHE" = "1" ] && command -v ccache >/dev/null 2>&1; then
  ccache -s || true
fi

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
