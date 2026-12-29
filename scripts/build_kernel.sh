#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/out/kernel_out}"
LINUX_DIR="${LINUX_DIR:-$ROOT_DIR/work/linux}"
KERNEL_REPO="${KERNEL_REPO:-https://github.com/hmtheboy154/Darkmatter-kernel.git}"
KERNEL_BRANCH="${KERNEL_BRANCH:-crimson}"

mkdir -p "$OUT_DIR" "$(dirname "$LINUX_DIR")"

if [ ! -d "$LINUX_DIR/.git" ]; then
  echo "[1/5] Cloning $KERNEL_REPO ($KERNEL_BRANCH)..."
  git clone --depth=1 --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$LINUX_DIR"
fi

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

echo "[2/5] Configuring Darkmatter Kernel 6.6 LTS x86_64 + TR10RS1 fragment (CC=$CC_WRAPPER ${LLVM_FLAG})..."
pushd "$LINUX_DIR" >/dev/null
# Remove optional missing KernelSU submodule hook in Darkmatter-kernel crimson
if [ ! -f drivers/kernelsu/Kconfig ]; then
  sed -i '/drivers\/kernelsu\/Kconfig/d' drivers/Kconfig
  sed -i '/kernelsu\//d' drivers/Makefile
fi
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

# Apply verified TR10RS1 hardware patches to Darkmatter-kernel 6.6 LTS (crimson)
python3 - <<'PY'
# 1) Bay Trail pinctrl (drivers/pinctrl/intel/pinctrl-baytrail.c):
#    - Clear BIOS direct_irq_en on SUS GPIO 3 (Goodix GT9271 INT) so it is not masked out
#    - Switch SCORE pin 94 (SIO_PWM0) from BIOS GPIO HIGH (mux:0) to LPSS PWM0 (mux:1, val=0x05)
#    - Refuse GPIO IRQ requests on alt-mux pins (protects SUS pin 35 USB_ULPI_DATA3 from BMA222E miswired ACPI IRQ)
p1 = "drivers/pinctrl/intel/pinctrl-baytrail.c"
s1 = open(p1, "r", encoding="utf-8").read()
if "TR10RS1_BYT_PINCTRL_66" not in s1:
    inc1_old = "#include <linux/pinctrl/pinctrl.h>\n"
    inc1_new = (
        "#include <linux/pinctrl/pinctrl.h>\n"
        "#include <linux/dmi.h>\n"
    )
    assert inc1_old in s1, "pinctrl-baytrail.c include needle not found"
    s1 = s1.replace(inc1_old, inc1_new, 1)

    mask_old = (
        "\t\tvalue = readl(reg);\n"
        "\t\tif (value & BYT_DIRECT_IRQ_EN) {"
    )
    mask_new = (
        "\t\tvalue = readl(reg);\n"
        "\t\t/* TR10RS1_BYT_PINCTRL_66: Goodix INT (SUS pin 3) & LPSS PWM0 (SCORE pin 94) */\n"
        "\t\tif (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\t\tif (chip->label && !strcmp(chip->label, \"INT33FC:02\") &&\n"
        "\t\t\t    pin == 3 && (value & BYT_DIRECT_IRQ_EN)) {\n"
        "\t\t\t\tvalue &= ~(BYT_DIRECT_IRQ_EN | BYT_TRIG_POS | BYT_TRIG_NEG | BYT_TRIG_LVL);\n"
        "\t\t\t\twritel(value, reg);\n"
        "\t\t\t\tdev_info(vg->dev, \"TR10RS1: cleared direct_irq_en on SUS GPIO 3 (Goodix INT)\\n\");\n"
        "\t\t\t} else if (chip->label && !strcmp(chip->label, \"INT33FC:00\") &&\n"
        "\t\t\t\t   pin == 94) {\n"
        "\t\t\t\tvoid __iomem *val_reg = byt_gpio_reg(vg, pin, BYT_VAL_REG);\n"
        "\t\t\t\tvalue = (value & ~BYT_PIN_MUX) | 1;\n"
        "\t\t\t\twritel(value, reg);\n"
        "\t\t\t\tif (val_reg)\n"
        "\t\t\t\t\twritel(0x05, val_reg);\n"
        "\t\t\t\tdev_info(vg->dev, \"TR10RS1: switched SCORE pin 94 (SIO_PWM0) to mux:1 for LPSS PWM0\\n\");\n"
        "\t\t\t}\n"
        "\t\t}\n"
        "\t\tif (value & BYT_DIRECT_IRQ_EN) {"
    )
    assert mask_old in s1, "pinctrl-baytrail.c byt_init_irq_valid_mask needle not found"
    s1 = s1.replace(mask_old, mask_new, 1)

    irq_old = (
        "\traw_spin_lock_irqsave(&byt_lock, flags);\n"
        "\tvalue = readl(reg);\n\n"
        "\tWARN(value & BYT_DIRECT_IRQ_EN,"
    )
    irq_new = (
        "\traw_spin_lock_irqsave(&byt_lock, flags);\n"
        "\tvalue = readl(reg);\n"
        "\tif ((value & BYT_PIN_MUX) != byt_get_gpio_mux(vg, hwirq)) {\n"
        "\t\traw_spin_unlock_irqrestore(&byt_lock, flags);\n"
        "\t\tdev_warn(vg->dev, \"TR10RS1: refusing GPIO IRQ on alt-mux pin %lu (mux %u)\\n\",\n"
        "\t\t\t hwirq, value & BYT_PIN_MUX);\n"
        "\t\treturn -EINVAL;\n"
        "\t}\n\n"
        "\tWARN(value & BYT_DIRECT_IRQ_EN,"
    )
    assert irq_old in s1, "pinctrl-baytrail.c byt_irq_type needle not found"
    s1 = s1.replace(irq_old, irq_new, 1)
    open(p1, "w", encoding="utf-8", newline="\n").write(s1)
    print("Patched drivers/pinctrl/intel/pinctrl-baytrail.c for TR10RS1 (Goodix, PWM0, ULPI IRQ protection)")

# 2) LPSS PWM0 platform lookup (drivers/pwm/pwm-lpss-platform.c):
#    Register pwm_soc_backlight lookup on 80860F09:00 -> 0000:00:02.0 (32 kHz) for TR10RS1 eDP backlight
p2 = "drivers/pwm/pwm-lpss-platform.c"
s2 = open(p2, "r", encoding="utf-8").read()
if "TR10RS1_LPSS_PWM0_LOOKUP" not in s2:
    inc2_old = "#include <linux/property.h>\n"
    inc2_new = (
        "#include <linux/property.h>\n"
        "#include <linux/pwm.h>\n"
        "#include <linux/dmi.h>\n"
    )
    assert inc2_old in s2, "pwm-lpss-platform.c include needle not found"
    s2 = s2.replace(inc2_old, inc2_new, 1)

    tbl2_old = "static int pwm_lpss_probe_platform(struct platform_device *pdev)\n"
    tbl2_new = (
        "/* TR10RS1_LPSS_PWM0_LOOKUP: bind 80860F09:00 PWM0 -> i915 0000:00:02.0 pwm_soc_backlight */\n"
        "static struct pwm_lookup tr10rs1_pwm_lookup[] = {\n"
        "\tPWM_LOOKUP(\"80860F09:00\", 0, \"0000:00:02.0\", \"pwm_soc_backlight\",\n"
        "\t\t   31250, PWM_POLARITY_NORMAL),\n"
        "};\n"
        "static bool tr10rs1_pwm_lookup_added;\n\n"
        "static int pwm_lpss_probe_platform(struct platform_device *pdev)\n"
    )
    assert tbl2_old in s2, "pwm-lpss-platform.c probe header needle not found"
    s2 = s2.replace(tbl2_old, tbl2_new, 1)

    prb2_old = "\tplatform_set_drvdata(pdev, lpwm);\n"
    prb2_new = (
        "\tplatform_set_drvdata(pdev, lpwm);\n"
        "\tif (!tr10rs1_pwm_lookup_added &&\n"
        "\t    !strcmp(dev_name(&pdev->dev), \"80860F09:00\") &&\n"
        "\t    dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\tpwm_add_table(tr10rs1_pwm_lookup, ARRAY_SIZE(tr10rs1_pwm_lookup));\n"
        "\t\ttr10rs1_pwm_lookup_added = true;\n"
        "\t\tdev_info(&pdev->dev, \"TR10RS1: registered LPSS PWM0 pwm_soc_backlight lookup (32kHz)\\n\");\n"
        "\t}\n"
    )
    assert prb2_old in s2, "pwm-lpss-platform.c platform_set_drvdata needle not found"
    s2 = s2.replace(prb2_old, prb2_new, 1)
    open(p2, "w", encoding="utf-8", newline="\n").write(s2)
    print("Patched drivers/pwm/pwm-lpss-platform.c for TR10RS1 LPSS PWM0 lookup")

# 2b) Intel LPSS PWM (drivers/pwm/pwm-lpss.c):
#     On Bay Trail LPSS PWM0, clearing PWM_ENABLE mid-HIGH freezes SIO_PWM0 permanently HIGH
#     (causing a glowing-black screen when brightness drops to 0). Always latch 0% duty (0xFF)
#     and wait >=3 full 32kHz periods for the pin to settle LOW before clearing PWM_ENABLE.
p2b = "drivers/pwm/pwm-lpss.c"
s2b = open(p2b, "r", encoding="utf-8").read()
if "TR10RS1_PWM_LPSS_ZERO_OFF" not in s2b:
    dis2b_old = (
        "\t} else if (pwm_is_enabled(pwm)) {\n"
        "\t\tpwm_lpss_write(pwm, pwm_lpss_read(pwm) & ~PWM_ENABLE);\n"
        "\t\tpm_runtime_put(chip->dev);\n"
        "\t}"
    )
    dis2b_new = (
        "\t} else if (pwm_is_enabled(pwm)) {\n"
        "\t\t/* TR10RS1_PWM_LPSS_ZERO_OFF: drive 0% duty & settle LOW before clearing PWM_ENABLE */\n"
        "\t\tif (!pwm_lpss_is_updating(pwm)) {\n"
        "\t\t\tpwm_lpss_prepare(lpwm, pwm, 0, state->period ? state->period : 31250);\n"
        "\t\t\tpwm_lpss_wait_for_update(pwm);\n"
        "\t\t}\n"
        "\t\tusleep_range(100, 200);\n"
        "\t\tpwm_lpss_write(pwm, pwm_lpss_read(pwm) & ~PWM_ENABLE);\n"
        "\t\tpm_runtime_put(chip->dev);\n"
        "\t}"
    )
    assert dis2b_old in s2b, "pwm-lpss.c pwm_lpss_apply disable needle not found"
    s2b = s2b.replace(dis2b_old, dis2b_new, 1)
    open(p2b, "w", encoding="utf-8", newline="\n").write(s2b)
    print("Patched drivers/pwm/pwm-lpss.c (TR10RS1_PWM_LPSS_ZERO_OFF: prevent SIO_PWM0 stuck-HIGH on disable)")

# 3) Intel i915 backlight (drivers/gpu/drm/i915/display/intel_backlight.c):
#    Use LPSS external PWM0 on Valleyview eDP (TR10RS1), guard NULL vbt.dsi.config,
#    keep PWM enabled while latching duty=0 before disable, and fall back cleanly to vlv_pwm_funcs
p3 = "drivers/gpu/drm/i915/display/intel_backlight.c"
s3 = open(p3, "r", encoding="utf-8").read()
if "TR10RS1_VLV_EDP_EXT_PWM" not in s3:
    set3_old = (
        "static void ext_pwm_set_backlight(const struct drm_connector_state *conn_state, u32 level)\n"
        "{\n"
        "\tstruct intel_panel *panel = &to_intel_connector(conn_state->connector)->panel;\n\n"
        "\tpwm_set_relative_duty_cycle(&panel->backlight.pwm_state, level, 100);\n"
        "\tpwm_apply_might_sleep(panel->backlight.pwm, &panel->backlight.pwm_state);\n"
        "}"
    )
    set3_new = (
        "/* TR10RS1_VLV_EDP_EXT_PWM: keep pwm_state.enabled intact so duty=0 latches before disable */\n"
        "static void ext_pwm_set_backlight(const struct drm_connector_state *conn_state, u32 level)\n"
        "{\n"
        "\tstruct intel_panel *panel = &to_intel_connector(conn_state->connector)->panel;\n\n"
        "\tpwm_set_relative_duty_cycle(&panel->backlight.pwm_state, level, 100);\n"
        "\tpwm_apply_might_sleep(panel->backlight.pwm, &panel->backlight.pwm_state);\n"
        "}"
    )
    assert set3_old in s3, "intel_backlight.c ext_pwm_set_backlight needle not found"
    s3 = s3.replace(set3_old, set3_new, 1)

    setup3_old = (
        "\t/* Get the right PWM chip for DSI backlight according to VBT */\n"
        "\tif (connector->panel.vbt.dsi.config->pwm_blc == PPS_BLC_PMIC) {\n"
        "\t\tpanel->backlight.pwm = pwm_get(i915->drm.dev, \"pwm_pmic_backlight\");\n"
        "\t\tdesc = \"PMIC\";\n"
        "\t} else {\n"
        "\t\tpanel->backlight.pwm = pwm_get(i915->drm.dev, \"pwm_soc_backlight\");\n"
        "\t\tdesc = \"SoC\";\n"
        "\t}\n\n"
        "\tif (IS_ERR(panel->backlight.pwm)) {\n"
        "\t\tdrm_err(&i915->drm, \"[CONNECTOR:%d:%s] Failed to get the %s PWM chip\\n\",\n"
        "\t\t\tconnector->base.base.id, connector->base.name, desc);\n"
        "\t\tpanel->backlight.pwm = NULL;\n"
        "\t\treturn -ENODEV;\n"
        "\t}"
    )
    setup3_new = (
        "\t/* Get the right PWM chip for DSI / Valleyview eDP backlight */\n"
        "\tif (connector->panel.vbt.dsi.config &&\n"
        "\t    connector->panel.vbt.dsi.config->pwm_blc == PPS_BLC_PMIC) {\n"
        "\t\tpanel->backlight.pwm = pwm_get(i915->drm.dev, \"pwm_pmic_backlight\");\n"
        "\t\tdesc = \"PMIC\";\n"
        "\t} else {\n"
        "\t\tpanel->backlight.pwm = pwm_get(i915->drm.dev, \"pwm_soc_backlight\");\n"
        "\t\tdesc = \"SoC\";\n"
        "\t}\n\n"
        "\tif (IS_ERR(panel->backlight.pwm)) {\n"
        "\t\tdrm_err(&i915->drm, \"[CONNECTOR:%d:%s] Failed to get %s PWM, falling back to VLV\\n\",\n"
        "\t\t\tconnector->base.base.id, connector->base.name, desc);\n"
        "\t\tpanel->backlight.pwm = NULL;\n"
        "\t\treturn vlv_setup_backlight(connector, pipe);\n"
        "\t}"
    )
    assert setup3_old in s3, "intel_backlight.c ext_pwm_setup_backlight needle not found"
    s3 = s3.replace(setup3_old, setup3_new, 1)

    en3_old = (
        "\t} else {\n"
        "\t\t/* Set period from VBT frequency, leave other settings at 0. */\n"
        "\t\tpanel->backlight.pwm_state.period =\n"
        "\t\t\tNSEC_PER_SEC / get_vbt_pwm_freq(connector);\n"
        "\t}"
    )
    en3_new = (
        "\t} else {\n"
        "\t\t/* TR10RS1: BIOS leaves LPSS PWM0 disabled at boot; enable at 32kHz 100% duty */\n"
        "\t\tpanel->backlight.pwm_state.period = 31250;\n"
        "\t\tpanel->backlight.pwm_state.duty_cycle = 31250;\n"
        "\t\tpanel->backlight.pwm_state.polarity = PWM_POLARITY_NORMAL;\n"
        "\t\tpanel->backlight.pwm_state.enabled = true;\n"
        "\t\tpwm_apply_might_sleep(panel->backlight.pwm, &panel->backlight.pwm_state);\n"
        "\t\tpanel->backlight.pwm_enabled = true;\n"
        "\t}"
    )
    assert en3_old in s3, "intel_backlight.c ext_pwm_setup_backlight else needle not found"
    s3 = s3.replace(en3_old, en3_new, 1)

    sel3_old = (
        "\t} else if (IS_VALLEYVIEW(i915) || IS_CHERRYVIEW(i915)) {\n"
        "\t\tif (connector->base.connector_type == DRM_MODE_CONNECTOR_DSI) {\n"
        "\t\t\tpanel->backlight.pwm_funcs = &ext_pwm_funcs;\n"
        "\t\t} else {\n"
        "\t\t\tpanel->backlight.pwm_funcs = &vlv_pwm_funcs;\n"
        "\t\t}"
    )
    sel3_new = (
        "\t} else if (IS_VALLEYVIEW(i915) || IS_CHERRYVIEW(i915)) {\n"
        "\t\tif (connector->base.connector_type == DRM_MODE_CONNECTOR_DSI ||\n"
        "\t\t    (IS_VALLEYVIEW(i915) &&\n"
        "\t\t     connector->base.connector_type == DRM_MODE_CONNECTOR_eDP)) {\n"
        "\t\t\tpanel->backlight.pwm_funcs = &ext_pwm_funcs;\n"
        "\t\t} else {\n"
        "\t\t\tpanel->backlight.pwm_funcs = &vlv_pwm_funcs;\n"
        "\t\t}"
    )
    assert sel3_old in s3, "intel_backlight.c intel_backlight_init_funcs needle not found"
    s3 = s3.replace(sel3_old, sel3_new, 1)

    # Fix crimson brightness==0 race AND s2idle resume backlight-on-zero bug (bug suspension.mp4):
    # 1) Never turn backlight back on at 100% during i915_drm_resume if Android brightness == 0
    # 2) Always cut eDP backlight power (PP_CONTROL) on 0 & never re-enable on 2nd 0 write
    en0_old = (
        "\tif (panel->backlight.level <= panel->backlight.min) {\n"
        "\t\tpanel->backlight.level = panel->backlight.max;\n"
    )
    en0_new = (
        "\t/* TR10RS1: keep backlight OFF across s2idle/i915_drm_resume when Android brightness == 0;\n"
        "\t * if userspace already wrote a target brightness to bd->props.brightness while blocked on\n"
        "\t * connection_mutex during eDP link training, sync panel->backlight.level from it instead\n"
        "\t * of clobbering it to panel->backlight.max (100%). */\n"
        "\tif (panel->backlight.device) {\n"
        "\t\tu32 user_bl = READ_ONCE(panel->backlight.device->props.brightness);\n\n"
        "\t\tif (user_bl == 0) {\n"
        "\t\t\tpanel->backlight.enabled = false;\n"
        "\t\t\tpanel->backlight.device->props.power = FB_BLANK_POWERDOWN;\n"
        "\t\t\treturn;\n"
        "\t\t}\n"
        "\t\tif (panel->backlight.level <= panel->backlight.min)\n"
        "\t\t\tpanel->backlight.level = scale(user_bl, 0,\n"
        "\t\t\t\t\t\t       panel->backlight.device->props.max_brightness,\n"
        "\t\t\t\t\t\t       panel->backlight.min,\n"
        "\t\t\t\t\t\t       panel->backlight.max);\n"
        "\t}\n\n"
        "\tif (panel->backlight.level <= panel->backlight.min) {\n"
        "\t\tpanel->backlight.level = panel->backlight.max;\n"
    )
    assert en0_old in s3, "intel_backlight.c __intel_backlight_enable needle not found"
    s3 = s3.replace(en0_old, en0_new, 1)

    zero3_old = (
        "\tstruct intel_connector *connector = to_intel_connector(conn_state->connector);\n"
        "\tstruct intel_crtc *crtc = to_intel_crtc(conn_state->crtc);\n"
        "\tstruct intel_crtc_state *crtc_state = to_intel_crtc_state(crtc->base.state);\n"
        "\tstruct drm_i915_private *i915 = to_i915(connector->base.dev);\n"
        "\tstruct intel_panel *panel = &connector->panel;\n"
        "\tu32 hw_level;\n\n"
        "\tif (!panel->backlight.present)\n"
        "\t\treturn;\n\n"
        "\t// HACK: Turn off display completely when brightness is set to 0\n"
        "\tif (user_level == 0 && panel->backlight.enabled) {\n"
        "\t\tintel_backlight_disable(conn_state);\n"
        "\t} else if (!panel->backlight.enabled) {\n"
        "\t\tintel_backlight_enable(crtc_state, conn_state);\n"
        "\t}"
    )
    zero3_new = (
        "\tstruct intel_connector *connector;\n"
        "\tstruct intel_crtc *crtc;\n"
        "\tstruct intel_crtc_state *crtc_state;\n"
        "\tstruct drm_i915_private *i915;\n"
        "\tstruct intel_panel *panel;\n"
        "\tu32 hw_level;\n\n"
        "\tif (!conn_state)\n"
        "\t\treturn;\n\n"
        "\tconnector = to_intel_connector(conn_state->connector);\n"
        "\tcrtc = conn_state->crtc ? to_intel_crtc(conn_state->crtc) : NULL;\n"
        "\tcrtc_state = (crtc && crtc->base.state) ? to_intel_crtc_state(crtc->base.state) : NULL;\n"
        "\ti915 = to_i915(connector->base.dev);\n"
        "\tpanel = &connector->panel;\n\n"
        "\tif (!panel->backlight.present)\n"
        "\t\treturn;\n\n"
        "\t/* TR10RS1: cut eDP backlight power (PP_CONTROL) on 0 & never re-enable on 2nd 0 write;\n"
        "\t * guard NULL conn_state->crtc so light@2.0-service never oopses holding connection_mutex. */\n"
        "\tif (user_level == 0) {\n"
        "\t\tif (panel->backlight.enabled) {\n"
        "\t\t\tif (panel->backlight.power)\n"
        "\t\t\t\tpanel->backlight.power(connector, false);\n"
        "\t\t\tintel_backlight_disable(conn_state);\n"
        "\t\t}\n"
        "\t} else if (!panel->backlight.enabled && crtc_state &&\n"
        "\t\t   crtc_state->uapi.crtc && crtc_state->uapi.active) {\n"
        "\t\tpanel->backlight.level = scale_user_to_hw(connector, user_level, user_max);\n"
        "\t\tintel_backlight_enable(crtc_state, conn_state);\n"
        "\t\tif (panel->backlight.power)\n"
        "\t\t\tpanel->backlight.power(connector, true);\n"
        "\t}"
    )
    assert zero3_old in s3, "intel_backlight.c brightness==0 hack needle not found"
    s3 = s3.replace(zero3_old, zero3_new, 1)

    # Also ensure if ext_pwm_setup_backlight fell back to vlv, pwm_funcs switches to vlv_pwm_funcs
    fb3_old = "static const struct intel_panel_bl_funcs ext_pwm_funcs = {"
    fb3_new = "static const struct intel_panel_bl_funcs vlv_pwm_funcs;\n\nstatic const struct intel_panel_bl_funcs ext_pwm_funcs = {"
    assert fb3_old in s3, "intel_backlight.c ext_pwm_funcs needle not found"
    # Actually place forward decl right before ext_pwm_setup_backlight so ext_pwm_setup_backlight can assign &vlv_pwm_funcs
    s3 = s3.replace(
        "static int ext_pwm_setup_backlight(struct intel_connector *connector,",
        "static const struct intel_panel_bl_funcs vlv_pwm_funcs;\n\nstatic int ext_pwm_setup_backlight(struct intel_connector *connector,",
        1,
    )
    s3 = s3.replace(
        "\t\tpanel->backlight.pwm = NULL;\n\t\treturn vlv_setup_backlight(connector, pipe);",
        "\t\tpanel->backlight.pwm = NULL;\n\t\tpanel->backlight.pwm_funcs = &vlv_pwm_funcs;\n\t\treturn vlv_setup_backlight(connector, pipe);",
        1,
    )
    open(p3, "w", encoding="utf-8", newline="\n").write(s3)
    print("Patched drivers/gpu/drm/i915/display/intel_backlight.c for Valleyview LPSS PWM0 eDP backlight")

# 4) Audio bytcr_rt5640 (sound/soc/intel/boards/bytcr_rt5640.c):
#    Native TR10RS1 DMI quirk (SSP0->AIF1, 25 MHz MCLK, DMIC1 on IN1P) + 3.5mm HP jack on SUS GPIO 27
p4 = "sound/soc/intel/boards/bytcr_rt5640.c"
s4 = open(p4, "r", encoding="utf-8").read()
if "TR10RS1_EXT_HP_JACK" not in s4:
    dmi4_old = "static const struct dmi_system_id byt_rt5640_quirk_table[] = {\n"
    dmi4_new = (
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
        "\t\t.driver_data = (void *)(BYT_RT5640_DMIC1_MAP |\n"
        "\t\t\t\t\tBYT_RT5640_SSP0_AIF1 |\n"
        "\t\t\t\t\tBYT_RT5640_MCLK_EN |\n"
        "\t\t\t\t\tBYT_RT5640_MCLK_25MHZ),\n"
        "\t},\n"
    )
    assert dmi4_old in s4, "bytcr_rt5640.c quirk_table needle not found"
    s4 = s4.replace(dmi4_old, dmi4_new, 1)

    jack4_old = (
        "\t\tsnd_soc_component_set_jack(component, &priv->jack, &priv->jack_data);\n"
        "\t}"
    )
    jack4_new = (
        "\t\tsnd_soc_component_set_jack(component, &priv->jack, &priv->jack_data);\n"
        "\t} else if (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\tret = snd_soc_card_jack_new_pins(card, \"Headset\",\n"
        "\t\t\t\t\t\t SND_JACK_HEADPHONE,\n"
        "\t\t\t\t\t\t &priv->jack, rt5640_pins,\n"
        "\t\t\t\t\t\t ARRAY_SIZE(rt5640_pins));\n"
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
    assert jack4_old in s4, "bytcr_rt5640.c jack init needle not found"
    s4 = s4.replace(jack4_old, jack4_new, 1)
    open(p4, "w", encoding="utf-8", newline="\n").write(s4)
    print("Patched sound/soc/intel/boards/bytcr_rt5640.c for TR10RS1 SSP0-AIF1 + DMIC1(IN1P) + SUS GPIO 27 jack")

# 5) USB Peripheral DWC3 PCI (drivers/usb/dwc3/dwc3-pci.c):
#    (platform_bytcr_gpios cs/reset swap is already fixed upstream in 6.6!)
#    Force USB 2.0 high-speed, disable SUSPHY, and re-enable Bay Trail ULPI refclock on resume
p5 = "drivers/usb/dwc3/dwc3-pci.c"
s5 = open(p5, "r", encoding="utf-8").read()
if "TR10RS1_BYT_DWC3_ULPI" not in s5:
    dwc5_old = (
        "static const struct property_entry dwc3_pci_intel_properties[] = {\n"
        "\tPROPERTY_ENTRY_STRING(\"dr_mode\", \"peripheral\"),\n"
        "\tPROPERTY_ENTRY_BOOL(\"linux,sysdev_is_parent\"),\n"
        "\t{}\n"
        "};"
    )
    dwc5_new = (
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
    assert dwc5_old in s5, "dwc3-pci.c dwc3_pci_intel_properties needle not found"
    s5 = s5.replace(dwc5_old, dwc5_new, 1)

    res5_old = (
        "static int dwc3_pci_resume(struct device *dev)\n"
        "{\n"
        "\tstruct dwc3_pci\t\t*dwc = dev_get_drvdata(dev);\n\n"
        "\treturn dwc3_pci_dsm(dwc, PCI_INTEL_BXT_STATE_D0);\n"
        "}"
    )
    res5_new = (
        "static int dwc3_pci_resume(struct device *dev)\n"
        "{\n"
        "\tstruct dwc3_pci\t\t*dwc = dev_get_drvdata(dev);\n\n"
        "\tif (dwc->pci->vendor == PCI_VENDOR_ID_INTEL &&\n"
        "\t    dwc->pci->device == PCI_DEVICE_ID_INTEL_BYT)\n"
        "\t\tdwc3_byt_enable_ulpi_refclock(dwc->pci);\n\n"
        "\treturn dwc3_pci_dsm(dwc, PCI_INTEL_BXT_STATE_D0);\n"
        "}"
    )
    assert res5_old in s5, "dwc3-pci.c dwc3_pci_resume needle not found"
    s5 = s5.replace(res5_old, res5_new, 1)
    open(p5, "w", encoding="utf-8", newline="\n").write(s5)
    print("Patched drivers/usb/dwc3/dwc3-pci.c for Bay Trail ULPI HS & resume refclk")

# 6) TI TUSB1210 ULPI PHY (drivers/phy/ti/phy-tusb1210.c):
#    Apply TR10RS1 factory eye diagram tuning (0x6f) and keep PHY alive across s2idle suspend
p6 = "drivers/phy/ti/phy-tusb1210.c"
s6 = open(p6, "r", encoding="utf-8").read()
if "TR10RS1_TUSB1210_66" not in s6:
    inc6_old = "#include <linux/phy/ulpi_phy.h>\n"
    inc6_new = (
        "#include <linux/phy/ulpi_phy.h>\n"
        "#include <linux/dmi.h>\n"
    )
    assert inc6_old in s6, "phy-tusb1210.c include needle not found"
    s6 = s6.replace(inc6_old, inc6_new, 1)

    st6_old = "\tu8 vendor_specific2;\n"
    st6_new = "\tu8 vendor_specific2;\n\tbool is_tr10rs1; /* TR10RS1_TUSB1210_66 */\n"
    assert st6_old in s6, "phy-tusb1210.c struct tusb1210 needle not found"
    s6 = s6.replace(st6_old, st6_new, 1)

    off6_old = (
        "static int tusb1210_power_off(struct phy *phy)\n"
        "{\n"
        "\tstruct tusb1210 *tusb = phy_get_drvdata(phy);\n\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_reset, 0);\n"
        "\tgpiod_set_value_cansleep(tusb->gpio_cs, 0);\n\n"
        "\treturn 0;\n"
        "}"
    )
    off6_new = (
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
    assert off6_old in s6, "phy-tusb1210.c power_off needle not found"
    s6 = s6.replace(off6_old, off6_new, 1)

    prb6_old = "\tret = tusb1210_ulpi_write(tusb, TUSB1210_VENDOR_SPECIFIC2, reg);"
    prb6_new = (
        "\tif (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\ttusb->is_tr10rs1 = true;\n"
        "\t\treg = 0x6f;\n"
        "\t}\n\n"
        "\tret = tusb1210_ulpi_write(tusb, TUSB1210_VENDOR_SPECIFIC2, reg);"
    )
    assert prb6_old in s6, "phy-tusb1210.c ulpi_write needle not found"
    s6 = s6.replace(prb6_old, prb6_new, 1)
    open(p6, "w", encoding="utf-8", newline="\n").write(s6)
    print("Patched drivers/phy/ti/phy-tusb1210.c for TR10RS1 (0x6f eye tuning + keep PHY alive)")

# 7) TR10RS1 Micro-USB Dual-Role (PC Device on DWC3 + OTG Host on 0000:00:14.0 xhci_hcd) in extcon-axp288.c:
#    SUS GPIO 1 = D+/D- MUX (0=xHCI+PMIC, 1=DWC3), SUS GPIO 18 = OTG ID, NCORE GPIO 15 = 5V boost
#    Protected with iosf_mbi_block_punit_i2c_access() and non-fatal GPIO fallback
p7 = "drivers/extcon/extcon-axp288.c"
s7 = open(p7, "r", encoding="utf-8").read()
if "TR10RS1_USB_OTG_HOST" not in s7:
    inc7_old = "#include <linux/workqueue.h>\n"
    inc7_new = (
        "#include <linux/workqueue.h>\n"
        "#include <linux/gpio/consumer.h>\n"
        "#include <linux/gpio/machine.h>\n"
        "#include <linux/dmi.h>\n"
        "#include <linux/delay.h>\n"
    )
    assert inc7_old in s7, "extcon-axp288.c include needle not found"
    s7 = s7.replace(inc7_old, inc7_new, 1)

    cab7_old = "\tEXTCON_USB,\n\tEXTCON_NONE,"
    cab7_new = "\tEXTCON_USB,\n\tEXTCON_USB_HOST,\n\tEXTCON_NONE,"
    assert cab7_old in s7, "extcon-axp288.c cables needle not found"
    s7 = s7.replace(cab7_old, cab7_new, 1)

    st7_old = "\tunsigned int previous_cable;\n\tbool vbus_attach;\n};"
    st7_new = (
        "\tunsigned int previous_cable;\n"
        "\tbool vbus_attach;\n"
        "\t/* TR10RS1_USB_OTG_HOST: SUS1 D+/D- mux, SUS18 ID pin, NCORE15 5V VBUS boost, SUS26 red CHG LED gate */\n"
        "\tstruct gpio_desc *otg_mux;\n"
        "\tstruct gpio_desc *otg_id;\n"
        "\tstruct gpio_desc *otg_vbus;\n"
        "\tstruct gpio_desc *chg_led_off;\n"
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
        "\t\tGPIO_LOOKUP(\"INT33FC:02\", 26, \"chg-led-off\", GPIO_ACTIVE_HIGH),\n"
        "\t\t{}\n"
        "\t},\n"
        "};\n"
        "static bool tr10rs1_usb_mux_table_added;"
    )
    assert st7_old in s7, "extcon-axp288.c struct info needle not found"
    s7 = s7.replace(st7_old, st7_new, 1)

    guard7_old = (
        "\tbool vbus_attach = false;\n\n"
        "\tret = iosf_mbi_block_punit_i2c_access();"
    )
    guard7_new = (
        "\tbool vbus_attach = false;\n\n"
        "\tif (info->otg_host_active)\n"
        "\t\treturn 0;\n\n"
        "\tret = iosf_mbi_block_punit_i2c_access();"
    )
    assert guard7_old in s7, "extcon-axp288.c chrg_det guard needle not found"
    s7 = s7.replace(guard7_old, guard7_new, 1)

    evt7_old = (
        "\tif (vbus_attach) {\n"
        "\t\textcon_set_state_sync(info->edev, cable, vbus_attach);\n"
        "\t\tif (cable == EXTCON_CHG_USB_SDP)\n"
        "\t\t\textcon_set_state_sync(info->edev, EXTCON_USB,\n"
        "\t\t\t\t\t\tvbus_attach);\n\n"
        "\t\tinfo->previous_cable = cable;\n"
        "\t}"
    )
    evt7_new = (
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
    assert evt7_old in s7, "extcon-axp288.c handle_chrg_det_event needle not found"
    s7 = s7.replace(evt7_old, evt7_new, 1)

    put7_old = "static void axp288_put_role_sw(void *data)\n{"
    put7_new = (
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
        "\t\t\t/* TR10RS1: pull SUS GPIO 26 (charging_status_pin, active-LOW) HIGH before 5V boost so red LED stays OFF */\n"
        "\t\t\tif (info->chg_led_off)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->chg_led_off, 1);\n"
        "\t\t\tif (!iosf_mbi_block_punit_i2c_access()) {\n"
        "\t\t\t\t/* TR10RS1: disconnect VBUS path & disable charger while 5V OTG boost is active */\n"
        "\t\t\t\tregmap_update_bits(info->regmap, AXP20X_VBUS_IPSOUT_MGMT, BIT(7), BIT(7));\n"
        "\t\t\t\tregmap_update_bits(info->regmap, AXP20X_CHRG_CTRL1, BIT(7), 0);\n"
        "\t\t\t\tiosf_mbi_unblock_punit_i2c_access();\n"
        "\t\t\t}\n"
        "\t\t\tif (info->otg_mux)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->otg_mux, 0);\n"
        "\t\t\tif (info->otg_vbus)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->otg_vbus, 1);\n"
        "\t\t\tusleep_range(15000, 20000);\n"
        "\t\t\textcon_set_state_sync(info->edev, EXTCON_USB_HOST, true);\n"
        "\t\t\tdev_info(info->dev, \"TR10RS1: OTG Host attached (SUS18=0) -> MUX=0 (xHCI), 5V VBUS ON, red LED OFF (SUS26=1)\\n\");\n"
        "\t\t} else {\n"
        "\t\t\tif (info->chg_led_off)\n"
        "\t\t\t\tgpiod_set_value_cansleep(info->chg_led_off, 1);\n"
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
        "\t\tif (!iosf_mbi_block_punit_i2c_access()) {\n"
        "\t\t\t/* TR10RS1: restore VBUS path & re-enable charger after 5V OTG boost turns off */\n"
        "\t\t\tregmap_update_bits(info->regmap, AXP20X_VBUS_IPSOUT_MGMT, BIT(7), 0);\n"
        "\t\t\tregmap_update_bits(info->regmap, AXP20X_CHRG_CTRL1, BIT(7), BIT(7));\n"
        "\t\t\tiosf_mbi_unblock_punit_i2c_access();\n"
        "\t\t}\n"
        "\t\tif (info->chg_led_off)\n"
        "\t\t\tgpiod_set_value_cansleep(info->chg_led_off, 0);\n"
        "\t\tinfo->otg_host_active = false;\n"
        "\t\tif (info->otg_mux)\n"
        "\t\t\tgpiod_set_value_cansleep(info->otg_mux, 0);\n"
        "\t\tdev_info(info->dev, \"TR10RS1: OTG Host detached (SUS18=1) -> 5V VBUS OFF, red LED auto (SUS26=0)\\n\");\n"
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
        "\tmod_delayed_work(system_long_wq, &info->otg_id_work, msecs_to_jiffies(50));\n"
        "\treturn IRQ_HANDLED;\n"
        "}\n\n"
        "static void axp288_mux_check_work(struct work_struct *work)\n"
        "{\n"
        "\tstruct axp288_extcon_info *info =\n"
        "\t\tcontainer_of(work, struct axp288_extcon_info, mux_check_work.work);\n"
        "\tbool vbus = false;\n\n"
        "\tif (info->otg_host_active)\n"
        "\t\treturn;\n"
        "\tif (!iosf_mbi_block_punit_i2c_access()) {\n"
        "\t\tvbus = axp288_get_vbus_attach(info);\n"
        "\t\tiosf_mbi_unblock_punit_i2c_access();\n"
        "\t}\n"
        "\tif (vbus && info->previous_cable == EXTCON_NONE)\n"
        "\t\taxp288_handle_chrg_det_event(info);\n"
        "}\n\n"
        "static void axp288_cancel_mux_work(void *data)\n"
        "{\n"
        "\tstruct axp288_extcon_info *info = data;\n\n"
        "\tcancel_delayed_work_sync(&info->mux_check_work);\n"
        "\tcancel_delayed_work_sync(&info->otg_id_work);\n"
        "\tif (info->otg_vbus)\n"
        "\t\tgpiod_set_value_cansleep(info->otg_vbus, 0);\n"
        "\tif (info->chg_led_off)\n"
        "\t\tgpiod_set_value_cansleep(info->chg_led_off, 0);\n"
        "\tif (info->otg_host_active && !iosf_mbi_block_punit_i2c_access()) {\n"
        "\t\tregmap_update_bits(info->regmap, AXP20X_VBUS_IPSOUT_MGMT, BIT(7), 0);\n"
        "\t\tregmap_update_bits(info->regmap, AXP20X_CHRG_CTRL1, BIT(7), BIT(7));\n"
        "\t\tiosf_mbi_unblock_punit_i2c_access();\n"
        "\t}\n"
        "}\n\n"
        "static void axp288_put_role_sw(void *data)\n{"
    )
    assert put7_old in s7, "extcon-axp288.c put_role_sw needle not found"
    s7 = s7.replace(put7_old, put7_new, 1)

    prb7_old = (
        "\tret = iosf_mbi_block_punit_i2c_access();\n"
        "\tif (ret < 0)\n"
        "\t\treturn ret;\n\n"
        "\tinfo->vbus_attach = axp288_get_vbus_attach(info);"
    )
    prb7_new = (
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
        "\t\t\tdev_warn(dev, \"TR10RS1: otg-mux unavailable (%ld)\\n\", PTR_ERR(info->otg_mux));\n"
        "\t\t\tinfo->otg_mux = NULL;\n"
        "\t\t}\n"
        "\t\tinfo->otg_id = devm_gpiod_get_optional(dev, \"otg-id\", GPIOD_IN);\n"
        "\t\tif (IS_ERR(info->otg_id)) {\n"
        "\t\t\tif (PTR_ERR(info->otg_id) == -EPROBE_DEFER)\n"
        "\t\t\t\treturn -EPROBE_DEFER;\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: otg-id unavailable (%ld)\\n\", PTR_ERR(info->otg_id));\n"
        "\t\t\tinfo->otg_id = NULL;\n"
        "\t\t}\n"
        "\t\tinfo->otg_vbus = devm_gpiod_get_optional(dev, \"otg-vbus\", GPIOD_OUT_LOW);\n"
        "\t\tif (IS_ERR(info->otg_vbus)) {\n"
        "\t\t\tif (PTR_ERR(info->otg_vbus) == -EPROBE_DEFER)\n"
        "\t\t\t\treturn -EPROBE_DEFER;\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: otg-vbus unavailable (%ld)\\n\", PTR_ERR(info->otg_vbus));\n"
        "\t\t\tinfo->otg_vbus = NULL;\n"
        "\t\t}\n"
        "\t\tinfo->chg_led_off = devm_gpiod_get_optional(dev, \"chg-led-off\", GPIOD_OUT_LOW);\n"
        "\t\tif (IS_ERR(info->chg_led_off)) {\n"
        "\t\t\tif (PTR_ERR(info->chg_led_off) == -EPROBE_DEFER)\n"
        "\t\t\t\treturn -EPROBE_DEFER;\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: chg-led-off (SUS26) unavailable (%ld)\\n\", PTR_ERR(info->chg_led_off));\n"
        "\t\t\tinfo->chg_led_off = NULL;\n"
        "\t\t}\n"
        "\t\tif (info->otg_mux)\n"
        "\t\t\tdev_info(dev, \"TR10RS1: USB MUX (SUS1) ok, OTG ID (SUS18)=%s, 5V VBUS (NCORE15)=%s, LED gate (SUS26)=%s\\n\",\n"
        "\t\t\t\t info->otg_id ? \"ok\" : \"none\", info->otg_vbus ? \"ok\" : \"none\",\n"
        "\t\t\t\t info->chg_led_off ? \"ok\" : \"none\");\n"
        "\t}\n\n"
        "\tret = iosf_mbi_block_punit_i2c_access();\n"
        "\tif (ret < 0)\n"
        "\t\treturn ret;\n\n"
        "\tinfo->vbus_attach = axp288_get_vbus_attach(info);"
    )
    assert prb7_old in s7, "extcon-axp288.c probe vbus_attach needle not found"
    s7 = s7.replace(prb7_old, prb7_new, 1)

    en7_old = (
        "\tdevice_init_wakeup(dev, true);\n"
        "\tplatform_set_drvdata(pdev, info);\n\n"
        "\treturn 0;"
    )
    en7_new = (
        "\tdevice_init_wakeup(dev, true);\n"
        "\tplatform_set_drvdata(pdev, info);\n\n"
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
        "\t}\n"
        "\tif (info->otg_mux && !info->otg_host_active)\n"
        "\t\tschedule_delayed_work(&info->mux_check_work, msecs_to_jiffies(1500));\n\n"
        "\treturn 0;"
    )
    assert en7_old in s7, "extcon-axp288.c probe end needle not found"
    s7 = s7.replace(en7_old, en7_new, 1)

    isr7_old = (
        "\tstruct axp288_extcon_info *info = data;\n"
        "\tint ret;\n\n"
        "\tret = axp288_handle_chrg_det_event(info);"
    )
    isr7_new = (
        "\tstruct axp288_extcon_info *info = data;\n"
        "\tint ret;\n\n"
        "\t/* TR10RS1: keep system awake 3s on VBUS/BC1.2 IRQ so DCP 2A charger enable finishes across s2idle */\n"
        "\tpm_wakeup_event(info->dev, 3000);\n"
        "\tret = axp288_handle_chrg_det_event(info);"
    )
    assert isr7_old in s7, "extcon-axp288.c isr needle not found"
    s7 = s7.replace(isr7_old, isr7_new, 1)

    sus7_old = (
        "\tif (device_may_wakeup(dev))\n"
        "\t\tenable_irq_wake(info->irq[VBUS_RISING_IRQ]);"
    )
    sus7_new = (
        "\tif (device_may_wakeup(dev)) {\n"
        "\t\tenable_irq_wake(info->irq[VBUS_RISING_IRQ]);\n"
        "\t\tenable_irq_wake(info->irq[BC_USB_CHNG_IRQ]);\n"
        "\t}"
    )
    assert sus7_old in s7, "extcon-axp288.c suspend needle not found"
    s7 = s7.replace(sus7_old, sus7_new, 1)

    res7_old = (
        "\tif (device_may_wakeup(dev))\n"
        "\t\tdisable_irq_wake(info->irq[VBUS_RISING_IRQ]);\n\n"
        "\treturn 0;"
    )
    res7_new = (
        "\tif (device_may_wakeup(dev)) {\n"
        "\t\tdisable_irq_wake(info->irq[BC_USB_CHNG_IRQ]);\n"
        "\t\tdisable_irq_wake(info->irq[VBUS_RISING_IRQ]);\n"
        "\t}\n\n"
        "\tif (info && info->otg_id)\n"
        "\t\tmod_delayed_work(system_long_wq, &info->otg_id_work, msecs_to_jiffies(100));\n"
        "\tif (info && info->otg_mux && !info->otg_host_active) {\n"
        "\t\tinfo->previous_cable = EXTCON_NONE;\n"
        "\t\tschedule_delayed_work(&info->mux_check_work, msecs_to_jiffies(300));\n"
        "\t}\n\n"
        "\treturn 0;"
    )
    assert res7_old in s7, "extcon-axp288.c resume needle not found"
    s7 = s7.replace(res7_old, res7_new, 1)
    open(p7, "w", encoding="utf-8", newline="\n").write(s7)
    print("Patched drivers/extcon/extcon-axp288.c for TR10RS1 USB MUX + OTG Host")

# 8) ACPI GPIO quirks (drivers/gpio/gpiolib-acpi.c):
#    Use native 6.6 gpiolib_acpi_quirks[] to ignore bogus DSDT _E12 on INT33FC:02 pin 18 (SUS GPIO 18 = OTG ID)
p8 = "drivers/gpio/gpiolib-acpi.c"
s8 = open(p8, "r", encoding="utf-8").read()
if "TR10RS1_SKIP_AEI_SUS18" not in s8:
    q8_old = "static const struct dmi_system_id gpiolib_acpi_quirks[] __initconst = {\n"
    q8_new = (
        "static const struct dmi_system_id gpiolib_acpi_quirks[] __initconst = {\n"
        "\t{\n"
        "\t\t/* TR10RS1_SKIP_AEI_SUS18: DSDT _E12 on INT33FC:02 pin 18 is physically OTG ID */\n"
        "\t\t.matches = {\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_SYS_VENDOR, \"Intel Corporation\"),\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_PRODUCT_NAME, \"BayTrail Platform\"),\n"
        "\t\t\tDMI_MATCH(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044\"),\n"
        "\t\t},\n"
        "\t\t.driver_data = &(struct acpi_gpiolib_dmi_quirk) {\n"
        "\t\t\t.ignore_interrupt = \"INT33FC:02@18\",\n"
        "\t\t},\n"
        "\t},\n"
    )
    assert q8_old in s8, "gpiolib-acpi.c gpiolib_acpi_quirks needle not found"
    s8 = s8.replace(q8_old, q8_new, 1)

    req8_old = "\tdesc = acpi_request_own_gpiod(chip, agpio, 0, \"ACPI:Event\");"
    req8_new = (
        "\tif (!strcmp(dev_name(chip->parent), \"INT33FC:02\") && pin == 18 &&\n"
        "\t    acpi_gpio_in_ignore_list(ignore_interrupt, dev_name(chip->parent), pin)) {\n"
        "\t\tdev_info(chip->parent, \"TR10RS1: skipping ACPI:Event claim on OTG ID pin %u\\n\", pin);\n"
        "\t\treturn AE_OK;\n"
        "\t}\n\n"
        "\tdesc = acpi_request_own_gpiod(chip, agpio, 0, \"ACPI:Event\");"
    )
    assert req8_old in s8, "gpiolib-acpi.c acpi_request_own_gpiod needle not found"
    s8 = s8.replace(req8_old, req8_new, 1)
    open(p8, "w", encoding="utf-8", newline="\n").write(s8)
    print("Patched drivers/gpio/gpiolib-acpi.c (skip ACPI:Event claim on INT33FC:02@18 for TR10RS1)")

# 9) Wi-Fi RTL8723BS stability + SDIO keep power (os_intfs.c, ioctl_cfg80211.c, rtw_pwrctrl.c, sdio_intf.c, sdhci-acpi.c)
p9a = "drivers/staging/rtl8723bs/os_dep/os_intfs.c"
s9a = open(p9a, "r", encoding="utf-8").read()
if "TR10RS1_WIFI_RESUME_FIX" not in s9a:
    for old, new in [
        ("static int rtw_power_mgnt = 1;", "static int rtw_power_mgnt = 0;"),
        ("static int rtw_ips_mode = IPS_NORMAL;", "static int rtw_ips_mode = IPS_NONE;"),
        ("static int rtw_smart_ps = 2;", "static int rtw_smart_ps = 0;"),
        ("static int rtw_antdiv_cfg = 1;", "static int rtw_antdiv_cfg = 0;"),
        ("static uint rtw_max_roaming_times = 2;", "static uint rtw_max_roaming_times = 0;"),
        (
            "\tnetif_device_attach(pnetdev);\n\tnetif_carrier_on(pnetdev);",
            "\t/* TR10RS1_WIFI_RESUME_FIX: clear silent-suspend flag & notify wpa_supplicant cleanly after S0i3 */\n"
            "\tnetif_device_attach(pnetdev);\n"
            "\tpadapter->mlmepriv.not_indic_disco = 0;\n"
            "\trtw_set_to_roam(padapter, 0);\n"
            "\tnetif_carrier_off(pnetdev);\n"
            "\tif (check_fwstate(pmlmepriv, _FW_LINKED) ||\n"
            "\t    (padapter->rtw_wdev && padapter->rtw_wdev->connected))\n"
            "\t\trtw_indicate_disconnect(padapter);\n"
            "\trtw_netif_wake_queue(pnetdev);",
        ),
    ]:
        assert old in s9a, f"os_intfs.c needle not found: {old}"
        s9a = s9a.replace(old, new, 1)
    open(p9a, "w", encoding="utf-8", newline="\n").write(s9a)
    print("Patched drivers/staging/rtl8723bs/os_dep/os_intfs.c (stable non-LPS/non-IPS)")

p9b = "drivers/staging/rtl8723bs/os_dep/ioctl_cfg80211.c"
s9b = open(p9b, "r", encoding="utf-8").read()
if "TR10RS1_NO_CFG80211_PS" not in s9b:
    ps9_old = (
        "\trtw_wdev_priv->power_mgmt = enabled;\n\n"
        "\tif (!enabled)\n"
        "\t\tLPS_Leave(padapter, \"CFG80211_PWRMGMT\");"
    )
    ps9_new = (
        "\t/* TR10RS1_NO_CFG80211_PS: keep power_mgmt=false */\n"
        "\trtw_wdev_priv->power_mgmt = false;\n"
        "\tLPS_Leave(padapter, \"CFG80211_PWRMGMT\");"
    )
    assert ps9_old in s9b, "ioctl_cfg80211.c power_mgmt needle not found"
    s9b = s9b.replace(ps9_old, ps9_new, 1)
    open(p9b, "w", encoding="utf-8", newline="\n").write(s9b)
    print("Patched drivers/staging/rtl8723bs/os_dep/ioctl_cfg80211.c")

p9c = "drivers/staging/rtl8723bs/core/rtw_pwrctrl.c"
s9c = open(p9c, "r", encoding="utf-8").read()
if "TR10RS1_NO_LPS_ENTER" not in s9c:
    lps9_old = (
        "\tif (hal_btcoex_IsBtControlLps(padapter))\n"
        "\t\treturn;"
    )
    lps9_new = (
        "\t/* TR10RS1_NO_LPS_ENTER: disable FW LPS mode */\n"
        "\treturn;\n"
        "\tif (hal_btcoex_IsBtControlLps(padapter))\n"
        "\t\treturn;"
    )
    assert lps9_old in s9c, "rtw_pwrctrl.c LPS_Enter needle not found"
    s9c = s9c.replace(lps9_old, lps9_new, 1)
    open(p9c, "w", encoding="utf-8", newline="\n").write(s9c)
    print("Patched drivers/staging/rtl8723bs/core/rtw_pwrctrl.c")

p9d = "drivers/staging/rtl8723bs/os_dep/sdio_intf.c"
s9d = open(p9d, "r", encoding="utf-8").read()
if "TR10RS1_SDIO_KEEP_POWER" not in s9d:
    sd9_old = "\trtw_suspend_common(padapter);\n\n\treturn 0;\n}"
    sd9_new = (
        "\t/* TR10RS1_SDIO_KEEP_POWER: keep SDIO card powered across s2idle/suspend */\n"
        "\tif (sdio_get_host_pm_caps(func) & MMC_PM_KEEP_POWER)\n"
        "\t\tsdio_set_host_pm_flags(func, MMC_PM_KEEP_POWER);\n"
        "\trtw_suspend_common(padapter);\n\n\treturn 0;\n}"
    )
    assert sd9_old in s9d, "sdio_intf.c rtw_sdio_suspend needle not found"
    s9d = s9d.replace(sd9_old, sd9_new, 1)
    open(p9d, "w", encoding="utf-8", newline="\n").write(s9d)
    print("Patched drivers/staging/rtl8723bs/os_dep/sdio_intf.c")

p9e = "drivers/mmc/host/sdhci-acpi.c"
s9e = open(p9e, "r", encoding="utf-8").read()
if "TR10RS1_SDIO_NO_PM" not in s9e:
    sdio9_old = (
        "static const struct sdhci_acpi_slot sdhci_acpi_slot_int_sdio = {\n"
        "\t.quirks  = SDHCI_QUIRK_BROKEN_CARD_DETECTION |\n"
        "\t\t   SDHCI_QUIRK_NO_LED |\n"
        "\t\t   SDHCI_QUIRK_NO_ENDATTR_IN_NOPDESC,\n"
        "\t.quirks2 = SDHCI_QUIRK2_HOST_OFF_CARD_ON,\n"
        "\t.caps    = MMC_CAP_NONREMOVABLE | MMC_CAP_POWER_OFF_CARD |\n"
        "\t\t   MMC_CAP_WAIT_WHILE_BUSY,\n"
        "\t.flags   = SDHCI_ACPI_RUNTIME_PM,\n"
        "\t.pm_caps = MMC_PM_KEEP_POWER,"
    )
    sdio9_new = (
        "/* TR10RS1_SDIO_NO_PM: keep RTL8723BS SDIO powered (no ACPI _PS3 power-off) */\n"
        "static const struct sdhci_acpi_slot sdhci_acpi_slot_int_sdio = {\n"
        "\t.quirks  = SDHCI_QUIRK_BROKEN_CARD_DETECTION |\n"
        "\t\t   SDHCI_QUIRK_NO_LED |\n"
        "\t\t   SDHCI_QUIRK_NO_ENDATTR_IN_NOPDESC,\n"
        "\t.quirks2 = SDHCI_QUIRK2_HOST_OFF_CARD_ON,\n"
        "\t.caps    = MMC_CAP_NONREMOVABLE | MMC_CAP_WAIT_WHILE_BUSY,\n"
        "\t.pm_caps = MMC_PM_KEEP_POWER,"
    )
    assert sdio9_old in s9e, "sdhci-acpi.c sdhci_acpi_slot_int_sdio needle not found"
    s9e = s9e.replace(sdio9_old, sdio9_new, 1)
    sync9_old = "\t\t.probe_type\t\t= PROBE_PREFER_ASYNCHRONOUS,"
    sync9_new = "\t\t.probe_type\t\t= PROBE_FORCE_SYNCHRONOUS,"
    assert sync9_old in s9e, "sdhci-acpi.c PROBE_PREFER_ASYNCHRONOUS needle not found"
    s9e = s9e.replace(sync9_old, sync9_new, 1)
    open(p9e, "w", encoding="utf-8", newline="\n").write(s9e)
    print("Patched drivers/mmc/host/sdhci-acpi.c (no SDIO PM + synchronous MMC probe)")

# 10) AXP288 power button (drivers/input/misc/axp20x-pek.c):
#     1) Do not swallow AXP288_IRQ_POKN in resume_noirq so Android wakes the screen on 1st Power tap
#     2) Add 60ms release debounce (0ms press latency) so worn tactile switch chatter during long-press
#        never splits hold into OFF/ON flicker or triggers accidental double-tap camera launch
p10 = "drivers/input/misc/axp20x-pek.c"
s10 = open(p10, "r", encoding="utf-8").read()
if "TR10RS1_ANDROID_PEK_WAKE" not in s10:
    inc10_old = "#include <linux/slab.h>\n"
    inc10_new = (
        "#include <linux/jiffies.h>\n"
        "#include <linux/slab.h>\n"
        "#include <linux/spinlock.h>\n"
        "#include <linux/workqueue.h>\n"
    )
    assert inc10_old in s10, "axp20x-pek.c include needle not found"
    s10 = s10.replace(inc10_old, inc10_new, 1)

    st10_old = (
        "struct axp20x_pek {\n"
        "\tstruct axp20x_dev *axp20x;\n"
        "\tstruct input_dev *input;\n"
        "\tstruct axp20x_info *info;\n"
        "\tint irq_dbr;\n"
        "\tint irq_dbf;\n"
        "};"
    )
    st10_new = (
        "struct axp20x_pek {\n"
        "\tstruct axp20x_dev *axp20x;\n"
        "\tstruct input_dev *input;\n"
        "\tstruct axp20x_info *info;\n"
        "\tint irq_dbr;\n"
        "\tint irq_dbf;\n"
        "\tspinlock_t lock;\n"
        "\tstruct delayed_work release_work;\n"
        "\tbool pressed;\n"
        "\tbool pending_release;\n"
        "};"
    )
    assert st10_old in s10, "axp20x-pek.c struct needle not found"
    s10 = s10.replace(st10_old, st10_new, 1)

    irq10_old = (
        "static irqreturn_t axp20x_pek_irq(int irq, void *pwr)\n"
        "{\n"
        "\tstruct input_dev *idev = pwr;\n"
        "\tstruct axp20x_pek *axp20x_pek = input_get_drvdata(idev);\n\n"
        "\t/*\n"
        "\t * The power-button is connected to ground so a falling edge (dbf)\n"
        "\t * means it is pressed.\n"
        "\t */\n"
        "\tif (irq == axp20x_pek->irq_dbf)\n"
        "\t\tinput_report_key(idev, KEY_POWER, true);\n"
        "\telse if (irq == axp20x_pek->irq_dbr)\n"
        "\t\tinput_report_key(idev, KEY_POWER, false);\n\n"
        "\tinput_sync(idev);\n\n"
        "\treturn IRQ_HANDLED;\n"
        "}"
    )
    irq10_new = (
        "static void axp20x_pek_release_work(struct work_struct *work)\n"
        "{\n"
        "\tstruct axp20x_pek *axp20x_pek =\n"
        "\t\tcontainer_of(work, struct axp20x_pek, release_work.work);\n"
        "\tunsigned long flags;\n"
        "\tbool report_up = false;\n\n"
        "\tspin_lock_irqsave(&axp20x_pek->lock, flags);\n"
        "\tif (axp20x_pek->pending_release && axp20x_pek->pressed) {\n"
        "\t\taxp20x_pek->pending_release = false;\n"
        "\t\taxp20x_pek->pressed = false;\n"
        "\t\treport_up = true;\n"
        "\t}\n"
        "\tspin_unlock_irqrestore(&axp20x_pek->lock, flags);\n\n"
        "\tif (report_up && axp20x_pek->input) {\n"
        "\t\tinput_report_key(axp20x_pek->input, KEY_POWER, false);\n"
        "\t\tinput_sync(axp20x_pek->input);\n"
        "\t}\n"
        "}\n\n"
        "static void axp20x_pek_cancel_release(void *data)\n"
        "{\n"
        "\tstruct axp20x_pek *axp20x_pek = data;\n\n"
        "\tcancel_delayed_work_sync(&axp20x_pek->release_work);\n"
        "}\n\n"
        "static irqreturn_t axp20x_pek_irq(int irq, void *pwr)\n"
        "{\n"
        "\tstruct input_dev *idev = pwr;\n"
        "\tstruct axp20x_pek *axp20x_pek = input_get_drvdata(idev);\n"
        "\tunsigned long flags;\n"
        "\tbool report_down = false;\n\n"
        "\t/* TR10RS1: 0ms press + 60ms release debounce filters tactile switch chatter */\n"
        "\tif (irq == axp20x_pek->irq_dbf) {\n"
        "\t\tspin_lock_irqsave(&axp20x_pek->lock, flags);\n"
        "\t\taxp20x_pek->pending_release = false;\n"
        "\t\tif (!axp20x_pek->pressed) {\n"
        "\t\t\taxp20x_pek->pressed = true;\n"
        "\t\t\treport_down = true;\n"
        "\t\t}\n"
        "\t\tspin_unlock_irqrestore(&axp20x_pek->lock, flags);\n"
        "\t\tcancel_delayed_work(&axp20x_pek->release_work);\n"
        "\t\tif (report_down) {\n"
        "\t\t\tinput_report_key(idev, KEY_POWER, true);\n"
        "\t\t\tinput_sync(idev);\n"
        "\t\t}\n"
        "\t} else if (irq == axp20x_pek->irq_dbr) {\n"
        "\t\tspin_lock_irqsave(&axp20x_pek->lock, flags);\n"
        "\t\taxp20x_pek->pending_release = true;\n"
        "\t\tspin_unlock_irqrestore(&axp20x_pek->lock, flags);\n"
        "\t\tmod_delayed_work(system_wq, &axp20x_pek->release_work,\n"
        "\t\t\t\t msecs_to_jiffies(60));\n"
        "\t}\n\n"
        "\treturn IRQ_HANDLED;\n"
        "}"
    )
    assert irq10_old in s10, "axp20x-pek.c irq handler needle not found"
    s10 = s10.replace(irq10_old, irq10_new, 1)

    prb10_old = "\tinput_set_drvdata(idev, axp20x_pek);\n"
    prb10_new = (
        "\tinput_set_drvdata(idev, axp20x_pek);\n"
        "\tspin_lock_init(&axp20x_pek->lock);\n"
        "\tINIT_DELAYED_WORK(&axp20x_pek->release_work, axp20x_pek_release_work);\n"
        "\terror = devm_add_action_or_reset(&pdev->dev, axp20x_pek_cancel_release, axp20x_pek);\n"
        "\tif (error)\n"
        "\t\treturn error;\n"
    )
    assert prb10_old in s10, "axp20x-pek.c probe input_set_drvdata needle not found"
    s10 = s10.replace(prb10_old, prb10_new, 1)

    sus10_old = "\tstruct axp20x_pek *axp20x_pek = dev_get_drvdata(dev);\n\n\t/*"
    sus10_new = (
        "\tstruct axp20x_pek *axp20x_pek = dev_get_drvdata(dev);\n\n"
        "\tif (axp20x_pek->input)\n"
        "\t\tflush_delayed_work(&axp20x_pek->release_work);\n\n"
        "\t/*"
    )
    assert sus10_old in s10, "axp20x-pek.c suspend needle not found"
    s10 = s10.replace(sus10_old, sus10_new, 1)

    clr10_old = (
        "\tregmap_write(axp20x_pek->axp20x->regmap,\n"
        "\t\t     AXP20X_IRQ1_STATE + AXP288_IRQ_POKN / 8,\n"
        "\t\t     BIT(AXP288_IRQ_POKN % 8));"
    )
    clr10_new = "\t/* TR10RS1_ANDROID_PEK_WAKE: let KEY_POWER press+release wake Android after s2idle */"
    assert clr10_old in s10, "axp20x-pek.c resume_noirq POKN clear needle not found"
    s10 = s10.replace(clr10_old, clr10_new, 1)
    open(p10, "w", encoding="utf-8", newline="\n").write(s10)
    print("Patched drivers/input/misc/axp20x-pek.c (Android Power wake + 60ms release debounce)")

# 11) Intel iTCO watchdog (drivers/watchdog/iTCO_wdt.c):
#     Always halt during suspend and ping on resume
p11 = "drivers/watchdog/iTCO_wdt.c"
s11 = open(p11, "r", encoding="utf-8").read()
if "TR10RS1_TCO_PM_SAFE" not in s11:
    ns11_old = "\treturn acpi_target_system_state() == ACPI_STATE_S0;"
    ns11_new = "\treturn true; /* TR10RS1_TCO_PM_SAFE */"
    assert ns11_old in s11, "iTCO_wdt.c need_suspend needle not found"
    s11 = s11.replace(ns11_old, ns11_new, 1)

    res11_old = "\tif (p->suspended)\n\t\tiTCO_wdt_start(&p->wddev);"
    res11_new = "\tif (p->suspended) {\n\t\tiTCO_wdt_start(&p->wddev);\n\t\tiTCO_wdt_ping(&p->wddev);\n\t}"
    assert res11_old in s11, "iTCO_wdt.c resume_noirq needle not found"
    s11 = s11.replace(res11_old, res11_new, 1)
    open(p11, "w", encoding="utf-8", newline="\n").write(s11)
    print("Patched drivers/watchdog/iTCO_wdt.c for safe suspend/resume TCO reload")

# 12) Bosch BMA222E accelerometer (drivers/iio/accel/bmc150-accel-core.c):
#     Fall back to polled IIO mode when miswired ACPI IRQ on SUS pin 35 (ULPI) returns -EINVAL
p12 = "drivers/iio/accel/bmc150-accel-core.c"
s12 = open(p12, "r", encoding="utf-8").read()
if "TR10RS1_ACCEL_IRQ_FALLBACK" not in s12:
    acc12_old = (
        "\tif (irq > 0) {\n"
        "\t\tdata->irq = irq;\n"
        "\t\tret = devm_request_threaded_irq(dev, irq,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_handler,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_thread_handler,\n"
        "\t\t\t\t\t\tIRQF_TRIGGER_RISING,\n"
        "\t\t\t\t\t\tBMC150_ACCEL_IRQ_NAME,\n"
        "\t\t\t\t\t\tindio_dev);\n"
        "\t\tif (ret)\n"
        "\t\t\tgoto err_buffer_cleanup;"
    )
    acc12_new = (
        "\tif (irq > 0) {\n"
        "\t\tdata->irq = irq;\n"
        "\t\tret = devm_request_threaded_irq(dev, irq,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_handler,\n"
        "\t\t\t\t\t\tbmc150_accel_irq_thread_handler,\n"
        "\t\t\t\t\t\tIRQF_TRIGGER_RISING,\n"
        "\t\t\t\t\t\tBMC150_ACCEL_IRQ_NAME,\n"
        "\t\t\t\t\t\tindio_dev);\n"
        "\t\tif (ret) {\n"
        "\t\t\t/* TR10RS1_ACCEL_IRQ_FALLBACK: polled IIO mode without touching ULPI pin */\n"
        "\t\t\tdev_warn(dev, \"TR10RS1: accel IRQ %d unavailable (%d), using polled IIO mode\\n\", irq, ret);\n"
        "\t\t\tdata->irq = 0;\n"
        "\t\t}\n"
        "\t}\n"
        "\tif (data->irq > 0) {"
    )
    assert acc12_old in s12, "bmc150-accel-core.c irq probe needle not found"
    s12 = s12.replace(acc12_old, acc12_new, 1)
    open(p12, "w", encoding="utf-8", newline="\n").write(s12)
    print("Patched drivers/iio/accel/bmc150-accel-core.c for polled IIO fallback")

# 13) EFI bootloader control (drivers/firmware/efi/efibc.c)
p13 = "drivers/firmware/efi/efibc.c"
s13 = open(p13, "r", encoding="utf-8").read()
if "TR10RS1_EFIBC_FASTBOOT" not in s13:
    efi13_old = (
        "\tret = efibc_set_variable(L\"LoaderEntryRebootReason\", reason,\n"
        "\t\t\t\t ucs2_strlen(reason));\n"
        "\tif (ret || !data)\n"
        "\t\treturn NOTIFY_DONE;"
    )
    efi13_new = (
        "\t/* TR10RS1_EFIBC_FASTBOOT: always write LoaderEntryOneShot & map bootloader -> fastboot */\n"
        "\tret = efibc_set_variable(L\"LoaderEntryRebootReason\", reason,\n"
        "\t\t\t\t ucs2_strlen(reason));\n"
        "\tif (!data)\n"
        "\t\treturn NOTIFY_DONE;\n"
        "\tif (!strcmp((const char *)str, \"bootloader\"))\n"
        "\t\tstr = (const u8 *)\"fastboot\";"
    )
    assert efi13_old in s13, "efibc.c LoaderEntryOneShot needle not found"
    s13 = s13.replace(efi13_old, efi13_new, 1)
    open(p13, "w", encoding="utf-8", newline="\n").write(s13)
    print("Patched drivers/firmware/efi/efibc.c")

# 14) Canaima TR10RS1 cameras in x86-android-tablets (Phase 2):
#     BIOS hides camera sensors in DSDT; register OV2680 (i2c-2 0x37, CSI port 1, 1 lane, NCORE 17 & 21)
#     and GC0310 (i2c-2 0x21, CSI port 0, 1 lane, NCORE 16 reset & 22 pwdn), enable AXP288 P28P/P18P,
#     configure pmc_plt_clk_0/1 at 19.2 MHz, and attach V4L2 software_node graph to PCI 0000:00:03.0.
p14c = "drivers/platform/x86/x86-android-tablets/core.c"
s14c = open(p14c, "r", encoding="utf-8").read()
if "TR10RS1_LATE_INITCALL" not in s14c:
    c14_old = "module_init(x86_android_tablet_init);"
    c14_new = "/* TR10RS1_LATE_INITCALL: run after axp288_pmic_acpi and clk-pmc-atom probe */\nlate_initcall_sync(x86_android_tablet_init);"
    assert c14_old in s14c, "x86-android-tablets/core.c module_init needle not found"
    s14c = s14c.replace(c14_old, c14_new, 1)
    open(p14c, "w", encoding="utf-8", newline="\n").write(s14c)
    print("Patched drivers/platform/x86/x86-android-tablets/core.c (late_initcall_sync)")

p14h = "drivers/platform/x86/x86-android-tablets/x86-android-tablets.h"
s14h = open(p14h, "r", encoding="utf-8").read()
if "canaima_tr10rs1_info" not in s14h:
    h14_old = "extern const struct dmi_system_id x86_android_tablet_ids[];"
    h14_new = (
        "extern const struct x86_dev_info canaima_tr10rs1_info;\n"
        "extern const struct dmi_system_id x86_android_tablet_ids[];"
    )
    assert h14_old in s14h, "x86-android-tablets.h extern needle not found"
    s14h = s14h.replace(h14_old, h14_new, 1)
    open(p14h, "w", encoding="utf-8", newline="\n").write(s14h)
    print("Patched drivers/platform/x86/x86-android-tablets/x86-android-tablets.h")

p14d = "drivers/platform/x86/x86-android-tablets/dmi.c"
s14d = open(p14d, "r", encoding="utf-8").read()
if "canaima_tr10rs1_info" not in s14d:
    d14_old = "\t{\n\t\t/* Chuwi Hi8 (CWI509) */"
    d14_new = (
        "\t{\n"
        "\t\t/* Canaima / ECS TR10RS1 (Bay Trail + AXP288 + OV2680 + GC0310) */\n"
        "\t\t.ident = \"Canaima TR10RS1\",\n"
        "\t\t.matches = {\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_SYS_VENDOR, \"Intel Corporation\"),\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_PRODUCT_NAME, \"BayTrail Platform\"),\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\"),\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_BIOS_DATE, \"01/14/2015\"),\n"
        "\t\t},\n"
        "\t\t.driver_data = (void *)&canaima_tr10rs1_info,\n"
        "\t},\n"
        "\t{\n\t\t/* Chuwi Hi8 (CWI509) */"
    )
    assert d14_old in s14d, "x86-android-tablets/dmi.c Chuwi Hi8 needle not found"
    s14d = s14d.replace(d14_old, d14_new, 1)
    open(p14d, "w", encoding="utf-8", newline="\n").write(s14d)
    print("Patched drivers/platform/x86/x86-android-tablets/dmi.c")

p14o = "drivers/platform/x86/x86-android-tablets/other.c"
s14o = open(p14o, "r", encoding="utf-8").read()
if "canaima_tr10rs1_info" not in s14o:
    inc14_old = "#include <linux/platform_device.h>\n"
    inc14_new = (
        "#include <linux/clk.h>\n"
        "#include <linux/clkdev.h>\n"
        "#include <linux/pci.h>\n"
        "#include <linux/platform_device.h>\n"
        "#include <media/v4l2-fwnode.h>\n"
    )
    assert inc14_old in s14o, "x86-android-tablets/other.c include needle not found"
    s14o = s14o.replace(inc14_old, inc14_new, 1)

    tr10_block = """
/*
 * Canaima / ECS TR10RS1 (Bay Trail + AXP288 + AtomISP2400)
 * BIOS hides camera sensors in DSDT; instantiate OV2680 (rear, i2c-2 0x37, CSI port 1)
 * and GC0310 (front, i2c-2 0x21, CSI port 0) with V4L2 software_node graph,
 * NCORE GPIOs, 19.2 MHz PMC clocks, and AXP288 P28P/P18P camera rails.
 */
static const struct software_node tr10rs1_isp_port0_ep_node;
static const struct software_node tr10rs1_isp_port1_ep_node;
static const struct software_node tr10rs1_ov2680_ep_node;
static const struct software_node tr10rs1_gc0310_ep_node;

static const u32 tr10rs1_csi_data_lanes[] = { 1 };
static const u64 tr10rs1_ov2680_link_freqs[] = { 331200000ULL };

static const struct software_node_ref_args tr10rs1_isp_port0_ref[] = {
\tSOFTWARE_NODE_REFERENCE(&tr10rs1_gc0310_ep_node),
};

static const struct software_node_ref_args tr10rs1_isp_port1_ref[] = {
\tSOFTWARE_NODE_REFERENCE(&tr10rs1_ov2680_ep_node),
};

static const struct software_node_ref_args tr10rs1_ov2680_ep_ref[] = {
\tSOFTWARE_NODE_REFERENCE(&tr10rs1_isp_port1_ep_node),
};

static const struct software_node_ref_args tr10rs1_gc0310_ep_ref[] = {
\tSOFTWARE_NODE_REFERENCE(&tr10rs1_isp_port0_ep_node),
};

static const struct property_entry tr10rs1_isp_port0_ep_props[] = {
\tPROPERTY_ENTRY_U32_ARRAY("data-lanes", tr10rs1_csi_data_lanes),
\tPROPERTY_ENTRY_REF_ARRAY("remote-endpoint", tr10rs1_isp_port0_ref),
\t{ }
};

static const struct property_entry tr10rs1_isp_port1_ep_props[] = {
\tPROPERTY_ENTRY_U32_ARRAY("data-lanes", tr10rs1_csi_data_lanes),
\tPROPERTY_ENTRY_REF_ARRAY("remote-endpoint", tr10rs1_isp_port1_ref),
\t{ }
};

static const struct property_entry tr10rs1_ov2680_props[] = {
\tPROPERTY_ENTRY_U32("clock-frequency", 19200000),
\tPROPERTY_ENTRY_U32("rotation", 0),
\tPROPERTY_ENTRY_U32("orientation", V4L2_FWNODE_ORIENTATION_BACK),
\t{ }
};

static const struct property_entry tr10rs1_ov2680_ep_props[] = {
\tPROPERTY_ENTRY_U32("bus-type", V4L2_FWNODE_BUS_TYPE_CSI2_DPHY),
\tPROPERTY_ENTRY_U32_ARRAY("data-lanes", tr10rs1_csi_data_lanes),
\tPROPERTY_ENTRY_U64_ARRAY("link-frequencies", tr10rs1_ov2680_link_freqs),
\tPROPERTY_ENTRY_REF_ARRAY("remote-endpoint", tr10rs1_ov2680_ep_ref),
\t{ }
};

static const struct property_entry tr10rs1_gc0310_props[] = {
\tPROPERTY_ENTRY_U32("clock-frequency", 19200000),
\tPROPERTY_ENTRY_U32("rotation", 0),
\tPROPERTY_ENTRY_U32("orientation", V4L2_FWNODE_ORIENTATION_FRONT),
\t{ }
};

static const struct property_entry tr10rs1_gc0310_ep_props[] = {
\tPROPERTY_ENTRY_U32("bus-type", V4L2_FWNODE_BUS_TYPE_CSI2_DPHY),
\tPROPERTY_ENTRY_U32_ARRAY("data-lanes", tr10rs1_csi_data_lanes),
\tPROPERTY_ENTRY_REF_ARRAY("remote-endpoint", tr10rs1_gc0310_ep_ref),
\t{ }
};

static const struct software_node tr10rs1_isp_node = {
\t.name = "INT33F8-ISP",
};

static const struct software_node tr10rs1_isp_port0_node = {
\t.name = "port@0",
\t.parent = &tr10rs1_isp_node,
};

static const struct software_node tr10rs1_isp_port0_ep_node = {
\t.name = "endpoint@0",
\t.parent = &tr10rs1_isp_port0_node,
\t.properties = tr10rs1_isp_port0_ep_props,
};

static const struct software_node tr10rs1_isp_port1_node = {
\t.name = "port@1",
\t.parent = &tr10rs1_isp_node,
};

static const struct software_node tr10rs1_isp_port1_ep_node = {
\t.name = "endpoint@0",
\t.parent = &tr10rs1_isp_port1_node,
\t.properties = tr10rs1_isp_port1_ep_props,
};

static const struct software_node tr10rs1_ov2680_node = {
\t.name = "OVTI2680-1",
\t.properties = tr10rs1_ov2680_props,
};

static const struct software_node tr10rs1_ov2680_port_node = {
\t.name = "port@0",
\t.parent = &tr10rs1_ov2680_node,
};

static const struct software_node tr10rs1_ov2680_ep_node = {
\t.name = "endpoint@0",
\t.parent = &tr10rs1_ov2680_port_node,
\t.properties = tr10rs1_ov2680_ep_props,
};

static const struct software_node tr10rs1_gc0310_node = {
\t.name = "INT0310-0",
\t.properties = tr10rs1_gc0310_props,
};

static const struct software_node tr10rs1_gc0310_port_node = {
\t.name = "port@0",
\t.parent = &tr10rs1_gc0310_node,
};

static const struct software_node tr10rs1_gc0310_ep_node = {
\t.name = "endpoint@0",
\t.parent = &tr10rs1_gc0310_port_node,
\t.properties = tr10rs1_gc0310_ep_props,
};

static const struct software_node *tr10rs1_camera_swnodes[] = {
\t&tr10rs1_isp_node,
\t&tr10rs1_isp_port0_node,
\t&tr10rs1_isp_port0_ep_node,
\t&tr10rs1_isp_port1_node,
\t&tr10rs1_isp_port1_ep_node,
\t&tr10rs1_ov2680_node,
\t&tr10rs1_ov2680_port_node,
\t&tr10rs1_ov2680_ep_node,
\t&tr10rs1_gc0310_node,
\t&tr10rs1_gc0310_port_node,
\t&tr10rs1_gc0310_ep_node,
\tNULL
};

static struct gpiod_lookup_table tr10rs1_ov2680_gpios = {
\t.dev_id = "i2c-ov2680",
\t.table = {
\t\tGPIO_LOOKUP("INT33FC:01", 17, "reset", GPIO_ACTIVE_LOW),
\t\tGPIO_LOOKUP("INT33FC:01", 21, "powerdown", GPIO_ACTIVE_LOW),
\t\t{ }
\t},
};

static struct gpiod_lookup_table tr10rs1_gc0310_gpios = {
\t.dev_id = "i2c-gc0310",
\t.table = {
\t\tGPIO_LOOKUP("INT33FC:01", 16, "reset", GPIO_ACTIVE_LOW),
\t\tGPIO_LOOKUP("INT33FC:01", 22, "powerdown", GPIO_ACTIVE_HIGH),
\t\t{ }
\t},
};

static struct gpiod_lookup_table * const tr10rs1_gpios[] = {
\t&tr10rs1_ov2680_gpios,
\t&tr10rs1_gc0310_gpios,
\tNULL
};

/* Writable __initdata so tr10rs1_init() can populate .fwnode after registering swnodes */
static struct x86_i2c_client_info tr10rs1_i2c_clients[] __initdata = {
\t{
\t\t/* Rear camera: OmniVision OV2680 (2.0 MP, CSI port 1, 1 lane) on ACPI I2C2 (i2c-1 in 6.6, datasheet 0x36/0x10) */
\t\t.board_info = {
\t\t\t.type = "ov2680",
\t\t\t.addr = 0x36,
\t\t\t.dev_name = "ov2680",
\t\t},
\t\t.adapter_path = "\\\\_SB_.I2C2",
\t}, {
\t\t/* Front camera: GalaxyCore GC0310 (0.3 MP, CSI port 0, 1 lane) on ACPI I2C2 (i2c-1 in 6.6) */
\t\t.board_info = {
\t\t\t.type = "gc0310",
\t\t\t.addr = 0x21,
\t\t\t.dev_name = "gc0310",
\t\t},
\t\t.adapter_path = "\\\\_SB_.I2C2",
\t},
};

static void __init tr10rs1_setup_pmc_clk(const char *clk_name, const char *dev_id)
{
\tstruct clk *clk;
\tint ret;

\tclk = clk_get(NULL, clk_name);
\tif (IS_ERR(clk)) {
\t\tpr_warn("TR10RS1: failed to get %s (%ld)\\n", clk_name, PTR_ERR(clk));
\t\treturn;
\t}

\t/* Disable first if firmware enabled it at boot so rate can be changed to 19.2 MHz */
\tret = clk_prepare_enable(clk);
\tif (!ret)
\t\tclk_disable_unprepare(clk);
\tret = clk_set_rate(clk, 19200000);
\tif (ret)
\t\tpr_warn("TR10RS1: failed to set %s to 19.2 MHz (%d)\\n", clk_name, ret);
\telse
\t\tpr_info("TR10RS1: %s rate=%lu Hz -> %s\\n", clk_name, clk_get_rate(clk), dev_id);
\tclk_put(clk);

\tret = clk_add_alias("xvclk", dev_id, clk_name, NULL);
\tif (ret)
\t\tpr_warn("TR10RS1: clk_add_alias(%s -> %s) failed (%d)\\n", dev_id, clk_name, ret);
}

static int __init tr10rs1_init(void)
{
\tstruct fwnode_handle *isp_fwnode, *ov_fwnode, *gc_fwnode;
\tstruct pci_dev *isp_pdev;
\tunsigned long long p28_sta = 0, p18_sta = 0;
\tacpi_status status;
\tint ret;

\t/* Enable AXP288 camera power rails via BIOS ACPI PowerResources (ALDO1 2.8V + ELDO2 1.8V) */
\tstatus = acpi_evaluate_object(NULL, "\\\\_SB_.P28P._ON", NULL, NULL);
\tif (ACPI_FAILURE(status))
\t\tpr_warn("TR10RS1: \\\\_SB_.P28P._ON failed (%s)\\n", acpi_format_exception(status));
\tstatus = acpi_evaluate_object(NULL, "\\\\_SB_.P18P._ON", NULL, NULL);
\tif (ACPI_FAILURE(status))
\t\tpr_warn("TR10RS1: \\\\_SB_.P18P._ON failed (%s)\\n", acpi_format_exception(status));
\tacpi_evaluate_integer(NULL, "\\\\_SB_.P28P._STA", NULL, &p28_sta);
\tacpi_evaluate_integer(NULL, "\\\\_SB_.P18P._STA", NULL, &p18_sta);
\tpr_info("TR10RS1: camera rails P28P=%llu P18P=%llu\\n", p28_sta, p18_sta);

\t/* Configure Bay Trail PMC camera clocks (CLK0=rear OV2680, CLK1=front GC0310) to 19.2 MHz */
\ttr10rs1_setup_pmc_clk("pmc_plt_clk_0", "i2c-ov2680");
\ttr10rs1_setup_pmc_clk("pmc_plt_clk_1", "i2c-gc0310");

\tret = software_node_register_node_group(tr10rs1_camera_swnodes);
\tif (ret) {
\t\tpr_err("TR10RS1: software_node_register_node_group failed (%d)\\n", ret);
\t\treturn ret;
\t}

\tisp_fwnode = software_node_fwnode(&tr10rs1_isp_node);
\tov_fwnode = software_node_fwnode(&tr10rs1_ov2680_node);
\tgc_fwnode = software_node_fwnode(&tr10rs1_gc0310_node);
\tif (!isp_fwnode || !ov_fwnode || !gc_fwnode) {
\t\tsoftware_node_unregister_node_group(tr10rs1_camera_swnodes);
\t\treturn -ENODEV;
\t}

\tisp_pdev = pci_get_device(PCI_VENDOR_ID_INTEL, 0x0f38, NULL);
\tif (isp_pdev) {
\t\tif (!dev_fwnode(&isp_pdev->dev))
\t\t\tdevice_set_node(&isp_pdev->dev, isp_fwnode);
\t\telse
\t\t\tset_secondary_fwnode(&isp_pdev->dev, isp_fwnode);
\t\tpci_dev_put(isp_pdev);
\t} else {
\t\tpr_warn("TR10RS1: AtomISP PCI device 8086:0f38 not found\\n");
\t}

\ttr10rs1_i2c_clients[0].board_info.fwnode = ov_fwnode;
\ttr10rs1_i2c_clients[1].board_info.fwnode = gc_fwnode;

\tpr_info("TR10RS1: registered AtomISP2400 fwnode graph (ov2680@0x36 port1, gc0310@0x21 port0)\\n");
\treturn 0;
}

static void tr10rs1_exit(void)
{
\tsoftware_node_unregister_node_group(tr10rs1_camera_swnodes);
}

const struct x86_dev_info canaima_tr10rs1_info __initconst = {
\t.i2c_client_info = tr10rs1_i2c_clients,
\t.i2c_client_count = ARRAY_SIZE(tr10rs1_i2c_clients),
\t.gpiod_lookup_tables = tr10rs1_gpios,
\t.init = tr10rs1_init,
\t.exit = tr10rs1_exit,
};
"""
    s14o = s14o.rstrip() + "\n" + tr10_block
    open(p14o, "w", encoding="utf-8", newline="\n").write(s14o)
    print("Patched drivers/platform/x86/x86-android-tablets/other.c for Canaima TR10RS1 cameras")

# 15) OmniVision OV2680 (drivers/media/i2c/ov2680.c):
#     Support optional second reset_gpio alongside pwdn_gpio (TR10RS1 uses both NCORE 17 & 21 active-low)
#     and add I2C id_table so non-ACPI x86-android-tablets i2c_board_info binds cleanly.
p15 = "drivers/media/i2c/ov2680.c"
s15 = open(p15, "r", encoding="utf-8").read()
if "TR10RS1_OV2680_DUAL_GPIO" not in s15:
    st15_old = "\tstruct gpio_desc\t\t*pwdn_gpio;\n"
    st15_new = (
        "\tstruct gpio_desc\t\t*pwdn_gpio;\n"
        "\tstruct gpio_desc\t\t*reset_gpio; /* TR10RS1_OV2680_DUAL_GPIO */\n"
    )
    assert st15_old in s15, "ov2680.c struct pwdn_gpio needle not found"
    s15 = s15.replace(st15_old, st15_new, 1)

    pu15_old = (
        "static void ov2680_power_up(struct ov2680_dev *sensor)\n"
        "{\n"
        "\tif (!sensor->pwdn_gpio)\n"
        "\t\treturn;\n\n"
        "\tgpiod_set_value(sensor->pwdn_gpio, 0);\n"
        "\tusleep_range(5000, 10000);\n"
        "}\n\n"
        "static void ov2680_power_down(struct ov2680_dev *sensor)\n"
        "{\n"
        "\tif (!sensor->pwdn_gpio)\n"
        "\t\treturn;\n\n"
        "\tgpiod_set_value(sensor->pwdn_gpio, 1);\n"
        "\tusleep_range(5000, 10000);\n"
        "}"
    )
    pu15_new = (
        "static void ov2680_power_up(struct ov2680_dev *sensor)\n"
        "{\n"
        "\tif (sensor->pwdn_gpio) {\n"
        "\t\tgpiod_set_value_cansleep(sensor->pwdn_gpio, 0);\n"
        "\t\tusleep_range(5000, 10000);\n"
        "\t}\n"
        "\tif (sensor->reset_gpio) {\n"
        "\t\tgpiod_set_value_cansleep(sensor->reset_gpio, 0);\n"
        "\t\tusleep_range(5000, 10000);\n"
        "\t}\n"
        "}\n\n"
        "static void ov2680_power_down(struct ov2680_dev *sensor)\n"
        "{\n"
        "\tif (sensor->reset_gpio)\n"
        "\t\tgpiod_set_value_cansleep(sensor->reset_gpio, 1);\n"
        "\tif (sensor->pwdn_gpio)\n"
        "\t\tgpiod_set_value_cansleep(sensor->pwdn_gpio, 1);\n"
        "\tif (sensor->pwdn_gpio || sensor->reset_gpio)\n"
        "\t\tusleep_range(5000, 10000);\n"
        "}"
    )
    assert pu15_old in s15, "ov2680.c power_up/down needle not found"
    s15 = s15.replace(pu15_old, pu15_new, 1)

    clk15_old = (
        "\tif (!sensor->pwdn_gpio) {\n"
        "\t\tret = cci_write(sensor->regmap, OV2680_REG_SOFT_RESET, 0x01,\n"
        "\t\t\t\tNULL);\n"
        "\t\tif (ret != 0) {\n"
        "\t\t\tdev_err(sensor->dev, \"sensor soft reset failed\\n\");\n"
        "\t\t\tgoto err_disable_regulators;\n"
        "\t\t}\n"
        "\t\tusleep_range(1000, 2000);\n"
        "\t} else {\n"
        "\t\tov2680_power_down(sensor);\n"
        "\t\tov2680_power_up(sensor);\n"
        "\t}\n\n"
        "\tret = clk_prepare_enable(sensor->xvclk);\n"
        "\tif (ret < 0)\n"
        "\t\tgoto err_disable_regulators;\n\n"
        "\treturn 0;"
    )
    clk15_new = (
        "\t/* TR10RS1: enable XVCLK (19.2 MHz) BEFORE releasing XSHUTDN/RESET per OV2680 datasheet */\n"
        "\tret = clk_prepare_enable(sensor->xvclk);\n"
        "\tif (ret < 0)\n"
        "\t\tgoto err_disable_regulators;\n\n"
        "\tif (!sensor->pwdn_gpio) {\n"
        "\t\tret = cci_write(sensor->regmap, OV2680_REG_SOFT_RESET, 0x01,\n"
        "\t\t\t\tNULL);\n"
        "\t\tif (ret != 0) {\n"
        "\t\t\tdev_err(sensor->dev, \"sensor soft reset failed\\n\");\n"
        "\t\t\tclk_disable_unprepare(sensor->xvclk);\n"
        "\t\t\tgoto err_disable_regulators;\n"
        "\t\t}\n"
        "\t\tusleep_range(1000, 2000);\n"
        "\t} else {\n"
        "\t\tov2680_power_down(sensor);\n"
        "\t\tov2680_power_up(sensor);\n"
        "\t}\n\n"
        "\tusleep_range(5000, 10000);\n"
        "\treturn 0;"
    )
    assert clk15_old in s15, "ov2680.c power_on/clk_prepare_enable needle not found"
    s15 = s15.replace(clk15_old, clk15_new, 1)

    id15_old = (
        "\tret = ov2680_check_id(sensor);\n"
        "\tif (ret < 0)\n"
        "\t\tgoto err_powerdown;"
    )
    id15_new = (
        "\tret = ov2680_check_id(sensor);\n"
        "\tif (ret == -EREMOTEIO && client->addr == 0x36) {\n"
        "\t\t/* Try alternate OV2680 SID=1 I2C address 0x10 (8-bit 0x20) */\n"
        "\t\tclient->addr = 0x10;\n"
        "\t\tret = ov2680_check_id(sensor);\n"
        "\t\tif (ret < 0)\n"
        "\t\t\tclient->addr = 0x36;\n"
        "\t\telse\n"
        "\t\t\tdev_info(dev, \"TR10RS1: OV2680 detected at alternate I2C addr 0x10\\n\");\n"
        "\t}\n"
        "\tif (ret < 0)\n"
        "\t\tgoto err_powerdown;"
    )
    assert id15_old in s15, "ov2680.c ov2680_check_id needle not found"
    s15 = s15.replace(id15_old, id15_new, 1)

    dt15_old = (
        "\tgpio = devm_gpiod_get_optional(dev, \"powerdown\", GPIOD_OUT_HIGH);\n"
        "\tif (!gpio)\n"
        "\t\tgpio = devm_gpiod_get_optional(dev, \"reset\", GPIOD_OUT_HIGH);\n\n"
        "\tret = PTR_ERR_OR_ZERO(gpio);\n"
        "\tif (ret < 0) {\n"
        "\t\tdev_dbg(dev, \"error while getting reset gpio: %d\\n\", ret);\n"
        "\t\tgoto out_free_bus_cfg;\n"
        "\t}\n\n"
        "\tsensor->pwdn_gpio = gpio;"
    )
    dt15_new = (
        "\tgpio = devm_gpiod_get_optional(dev, \"powerdown\", GPIOD_OUT_HIGH);\n"
        "\tret = PTR_ERR_OR_ZERO(gpio);\n"
        "\tif (ret < 0) {\n"
        "\t\tdev_dbg(dev, \"error while getting powerdown gpio: %d\\n\", ret);\n"
        "\t\tgoto out_free_bus_cfg;\n"
        "\t}\n"
        "\tsensor->pwdn_gpio = gpio;\n\n"
        "\tgpio = devm_gpiod_get_optional(dev, \"reset\", GPIOD_OUT_HIGH);\n"
        "\tret = PTR_ERR_OR_ZERO(gpio);\n"
        "\tif (ret < 0) {\n"
        "\t\tdev_dbg(dev, \"error while getting reset gpio: %d\\n\", ret);\n"
        "\t\tgoto out_free_bus_cfg;\n"
        "\t}\n"
        "\tif (!sensor->pwdn_gpio)\n"
        "\t\tsensor->pwdn_gpio = gpio;\n"
        "\telse\n"
        "\t\tsensor->reset_gpio = gpio;"
    )
    assert dt15_old in s15, "ov2680.c parse_dt gpio needle not found"
    s15 = s15.replace(dt15_old, dt15_new, 1)

    drv15_old = (
        "static struct i2c_driver ov2680_i2c_driver = {\n"
        "\t.driver = {\n"
        "\t\t.name  = \"ov2680\",\n"
        "\t\t.pm = pm_sleep_ptr(&ov2680_pm_ops),\n"
        "\t\t.of_match_table\t= ov2680_dt_ids,\n"
        "\t\t.acpi_match_table = ov2680_acpi_ids,\n"
        "\t},\n"
        "\t.probe\t\t= ov2680_probe,\n"
        "\t.remove\t\t= ov2680_remove,\n"
        "};"
    )
    drv15_new = (
        "static const struct i2c_device_id ov2680_id[] = {\n"
        "\t{ \"ov2680\" },\n"
        "\t{ /* sentinel */ }\n"
        "};\n"
        "MODULE_DEVICE_TABLE(i2c, ov2680_id);\n\n"
        "static struct i2c_driver ov2680_i2c_driver = {\n"
        "\t.driver = {\n"
        "\t\t.name  = \"ov2680\",\n"
        "\t\t.pm = pm_sleep_ptr(&ov2680_pm_ops),\n"
        "\t\t.of_match_table\t= ov2680_dt_ids,\n"
        "\t\t.acpi_match_table = ov2680_acpi_ids,\n"
        "\t},\n"
        "\t.id_table\t= ov2680_id,\n"
        "\t.probe\t\t= ov2680_probe,\n"
        "\t.remove\t\t= ov2680_remove,\n"
        "};"
    )
    assert drv15_old in s15, "ov2680.c i2c_driver needle not found"
    s15 = s15.replace(drv15_old, drv15_new, 1)
    open(p15, "w", encoding="utf-8", newline="\n").write(s15)
    print("Patched drivers/media/i2c/ov2680.c (dual reset+pwdn GPIO + i2c id_table)")

# 16) GalaxyCore GC0310 (drivers/staging/media/atomisp/i2c/atomisp-gc0310.c):
#     Enable optional xvclk (pmc_plt_clk_1 at 19.2 MHz) on resume/suspend and add i2c id_table
#     so non-ACPI x86-android-tablets i2c_board_info binds cleanly.
p16 = "drivers/staging/media/atomisp/i2c/atomisp-gc0310.c"
s16 = open(p16, "r", encoding="utf-8").read()
if "TR10RS1_GC0310_XVCLK" not in s16:
    inc16_old = "#include <linux/delay.h>\n"
    inc16_new = (
        "#include <linux/clk.h>\n"
        "#include <linux/delay.h>\n"
    )
    assert inc16_old in s16, "atomisp-gc0310.c include needle not found"
    s16 = s16.replace(inc16_old, inc16_new, 1)

    st16_old = "\tstruct gpio_desc *powerdown;\n"
    st16_new = (
        "\tstruct gpio_desc *powerdown;\n"
        "\tstruct clk *xvclk; /* TR10RS1_GC0310_XVCLK */\n"
    )
    assert st16_old in s16, "atomisp-gc0310.c struct powerdown needle not found"
    s16 = s16.replace(st16_old, st16_new, 1)

    prb16_old = "\tmutex_init(&dev->input_lock);\n"
    prb16_new = (
        "\tdev->xvclk = devm_clk_get_optional(&client->dev, \"xvclk\");\n"
        "\tif (IS_ERR(dev->xvclk)) {\n"
        "\t\tfwnode_handle_put(dev->ep_fwnode);\n"
        "\t\treturn dev_err_probe(&client->dev, PTR_ERR(dev->xvclk), \"getting xvclk\\n\");\n"
        "\t}\n\n"
        "\tmutex_init(&dev->input_lock);\n"
    )
    assert prb16_old in s16, "atomisp-gc0310.c mutex_init needle not found"
    s16 = s16.replace(prb16_old, prb16_new, 1)

    pm16_old = (
        "static int gc0310_suspend(struct device *dev)\n"
        "{\n"
        "\tstruct v4l2_subdev *sd = dev_get_drvdata(dev);\n"
        "\tstruct gc0310_device *gc0310_dev = to_gc0310_sensor(sd);\n\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->powerdown, 1);\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->reset, 1);\n"
        "\treturn 0;\n"
        "}\n\n"
        "static int gc0310_resume(struct device *dev)\n"
        "{\n"
        "\tstruct v4l2_subdev *sd = dev_get_drvdata(dev);\n"
        "\tstruct gc0310_device *gc0310_dev = to_gc0310_sensor(sd);\n\n"
        "\tusleep_range(10000, 15000);\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->reset, 0);\n"
        "\tusleep_range(10000, 15000);\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->powerdown, 0);\n\n"
        "\treturn 0;\n"
        "}"
    )
    pm16_new = (
        "static int gc0310_suspend(struct device *dev)\n"
        "{\n"
        "\tstruct v4l2_subdev *sd = dev_get_drvdata(dev);\n"
        "\tstruct gc0310_device *gc0310_dev = to_gc0310_sensor(sd);\n\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->powerdown, 1);\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->reset, 1);\n"
        "\tclk_disable_unprepare(gc0310_dev->xvclk);\n"
        "\treturn 0;\n"
        "}\n\n"
        "static int gc0310_resume(struct device *dev)\n"
        "{\n"
        "\tstruct v4l2_subdev *sd = dev_get_drvdata(dev);\n"
        "\tstruct gc0310_device *gc0310_dev = to_gc0310_sensor(sd);\n"
        "\tint ret;\n\n"
        "\tret = clk_prepare_enable(gc0310_dev->xvclk);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n"
        "\tusleep_range(10000, 15000);\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->reset, 0);\n"
        "\tusleep_range(10000, 15000);\n"
        "\tgpiod_set_value_cansleep(gc0310_dev->powerdown, 0);\n\n"
        "\treturn 0;\n"
        "}"
    )
    assert pm16_old in s16, "atomisp-gc0310.c suspend/resume needle not found"
    s16 = s16.replace(pm16_old, pm16_new, 1)

    rm16_old = "\tfwnode_handle_put(dev->ep_fwnode);\n\tpm_runtime_disable(&client->dev);\n}"
    rm16_new = (
        "\tfwnode_handle_put(dev->ep_fwnode);\n"
        "\tpm_runtime_disable(&client->dev);\n"
        "\tif (!pm_runtime_status_suspended(&client->dev)) {\n"
        "\t\tgpiod_set_value_cansleep(dev->powerdown, 1);\n"
        "\t\tgpiod_set_value_cansleep(dev->reset, 1);\n"
        "\t\tclk_disable_unprepare(dev->xvclk);\n"
        "\t\tpm_runtime_set_suspended(&client->dev);\n"
        "\t}\n"
        "}"
    )
    assert rm16_old in s16, "atomisp-gc0310.c remove needle not found"
    s16 = s16.replace(rm16_old, rm16_new, 1)

    fn16_old = "\tdev->sd.fwnode = dev->ep_fwnode;\n"
    fn16_new = "\t/* TR10RS1: Linux 6.6 v4l2-async requires device fwnode (not endpoint) for swnode subdevs */\n\tdev->sd.fwnode = dev_fwnode(&client->dev);\n"
    assert fn16_old in s16, "atomisp-gc0310.c sd.fwnode needle not found"
    s16 = s16.replace(fn16_old, fn16_new, 1)

    exp16_old = "\t\tv4l2_ctrl_new_std(hdl, &ctrl_ops, V4L2_CID_EXPOSURE, 0, 4095, 1, 1023);\n"
    exp16_new = "\t\tv4l2_ctrl_new_std(hdl, &ctrl_ops, V4L2_CID_EXPOSURE, 0, 4095, 1, 480);\n"
    assert exp16_old in s16, "atomisp-gc0310.c exposure default needle not found"
    s16 = s16.replace(exp16_old, exp16_new, 1)

    # Keep upstream V4L2_CID_GAIN default (31 -> 31+32=63 < 64 stays in low-noise again=0x0) and stock reg 0x70=0x70

    drv16_old = (
        "static struct i2c_driver gc0310_driver = {\n"
        "\t.driver = {\n"
        "\t\t.name = \"gc0310\",\n"
        "\t\t.pm = pm_sleep_ptr(&gc0310_pm_ops),\n"
        "\t\t.acpi_match_table = gc0310_acpi_match,\n"
        "\t},\n"
        "\t.probe = gc0310_probe,\n"
        "\t.remove = gc0310_remove,\n"
        "};"
    )
    drv16_new = (
        "static const struct i2c_device_id gc0310_id[] = {\n"
        "\t{ \"gc0310\" },\n"
        "\t{ /* sentinel */ }\n"
        "};\n"
        "MODULE_DEVICE_TABLE(i2c, gc0310_id);\n\n"
        "static struct i2c_driver gc0310_driver = {\n"
        "\t.driver = {\n"
        "\t\t.name = \"gc0310\",\n"
        "\t\t.pm = pm_sleep_ptr(&gc0310_pm_ops),\n"
        "\t\t.acpi_match_table = gc0310_acpi_match,\n"
        "\t},\n"
        "\t.id_table = gc0310_id,\n"
        "\t.probe = gc0310_probe,\n"
        "\t.remove = gc0310_remove,\n"
        "};"
    )
    assert drv16_old in s16, "atomisp-gc0310.c i2c_driver needle not found"
    s16 = s16.replace(drv16_old, drv16_new, 1)
    open(p16, "w", encoding="utf-8", newline="\n").write(s16)
    print("Patched drivers/staging/media/atomisp/i2c/atomisp-gc0310.c (xvclk + i2c id_table)")

# 24) AXP288 Charger (drivers/power/supply/axp288_charger.c):
#     Linux 5.16+ forces VHOLD=4.4V (reg 0x30[5:3]=0x4), which throttles TR10RS1 charging to ~690mA
#     on normal Micro-USB cables that charged fast on Kernel 4.19. Lower VHOLD to 4.1V (0x1) on
#     TR10RS1 (AXP288 hardware still enforces max(VBAT + 0.15V, VHOLD) safely).
p24 = "drivers/power/supply/axp288_charger.c"
s24 = open(p24, "r", encoding="utf-8").read()
if "TR10RS1_AXP288_VHOLD" not in s24:
    vh24_old = (
        "\t\t/* Set Vhold to the factory default / recommended 4.4V */\n"
        "\t\tval = VBUS_ISPOUT_VHOLD_SET_4400MV << VBUS_ISPOUT_VHOLD_SET_BIT_POS;\n"
    )
    vh24_new = (
        "\t\t/* TR10RS1_AXP288_VHOLD: use 4.1V on TR10RS1 to avoid 4.4V cable-drop throttling (~690mA) */\n"
        "\t\tif (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\"))\n"
        "\t\t\tval = 0x1 << VBUS_ISPOUT_VHOLD_SET_BIT_POS;\n"
        "\t\telse\n"
        "\t\t\tval = VBUS_ISPOUT_VHOLD_SET_4400MV << VBUS_ISPOUT_VHOLD_SET_BIT_POS;\n"
    )
    assert vh24_old in s24, "axp288_charger.c VHOLD needle not found"
    s24 = s24.replace(vh24_old, vh24_new, 1)

    otg24_old = (
        "\telse if (acpi_dev_present(USB_HOST_EXTCON_HID, NULL, -1))\n"
        "\t\textcon_name = USB_HOST_EXTCON_NAME;\n"
    )
    otg24_new = (
        "\telse if (acpi_dev_present(USB_HOST_EXTCON_HID, NULL, -1))\n"
        "\t\textcon_name = USB_HOST_EXTCON_NAME;\n"
        "\telse if (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\"))\n"
        "\t\textcon_name = AXP288_EXTCON_DEV_NAME;\n"
    )
    assert otg24_old in s24, "axp288_charger.c otg extcon needle not found"
    s24 = s24.replace(otg24_old, otg24_new, 1)

    chg24_old = (
        "\tret = axp288_charger_vbus_path_select(info, !info->otg.id_short);\n"
        "\tif (ret < 0)\n"
        "\t\tdev_warn(&info->pdev->dev, \"vbus path disable failed\\n\");\n"
    )
    chg24_new = (
        "\tret = axp288_charger_vbus_path_select(info, !info->otg.id_short);\n"
        "\tif (ret < 0)\n"
        "\t\tdev_warn(&info->pdev->dev, \"vbus path disable failed\\n\");\n"
        "\tpower_supply_changed(info->psy_usb);\n"
    )
    assert chg24_old in s24, "axp288_charger.c otg_evt_worker needle not found"
    s24 = s24.replace(chg24_old, chg24_new, 1)
    open(p24, "w", encoding="utf-8", newline="\n").write(s24)
    print("Patched drivers/power/supply/axp288_charger.c (TR10RS1 VHOLD=4.1V + OTG EXTCON_USB_HOST)")

# 25) Intel eDP Panel Power Sequencer (drivers/gpu/drm/i915/display/intel_pps.c):
#     Do not re-assert EDP_BLC_ENABLE during s2idle/i915_drm_resume when Android brightness == 0
p25 = "drivers/gpu/drm/i915/display/intel_pps.c"
s25 = open(p25, "r", encoding="utf-8").read()
if "TR10RS1_PPS_RESPECT_BL0" not in s25:
    inc25_old = "#include \"g4x_dp.h\"\n"
    inc25_new = "#include <linux/backlight.h>\n#include \"g4x_dp.h\"\n"
    assert inc25_old in s25, "intel_pps.c include needle not found"
    s25 = s25.replace(inc25_old, inc25_new, 1)

    pps25_old = (
        "void intel_pps_backlight_on(struct intel_dp *intel_dp)\n"
        "{\n"
        "\tstruct drm_i915_private *dev_priv = dp_to_i915(intel_dp);\n"
        "\tintel_wakeref_t wakeref;\n"
    )
    pps25_new = (
        "void intel_pps_backlight_on(struct intel_dp *intel_dp)\n"
        "{\n"
        "\tstruct drm_i915_private *dev_priv = dp_to_i915(intel_dp);\n"
        "\tintel_wakeref_t wakeref;\n\n"
        "\t/* TR10RS1_PPS_RESPECT_BL0: keep eDP backlight OFF across background resume if brightness == 0 */\n"
        "\tif (intel_dp->attached_connector &&\n"
        "\t    intel_dp->attached_connector->panel.backlight.device &&\n"
        "\t    intel_dp->attached_connector->panel.backlight.device->props.brightness == 0)\n"
        "\t\treturn;\n"
    )
    assert pps25_old in s25, "intel_pps.c intel_pps_backlight_on needle not found"
    s25 = s25.replace(pps25_old, pps25_new, 1)

    dly25_old = (
        "\tintel_dp->pps.backlight_on_delay = get_delay(t8);\n"
        "\tintel_dp->pps.backlight_off_delay = get_delay(t9);\n"
    )
    dly25_new = (
        "\tintel_dp->pps.backlight_on_delay = get_delay(t8);\n"
        "\tintel_dp->pps.backlight_off_delay = get_delay(t9);\n"
        "\t/* TR10RS1: keep backlight dark during eDP TCON power-on/off so normally-white TN LCD never flashes white */\n"
        "\tif (IS_VALLEYVIEW(dev_priv)) {\n"
        "\t\tif (intel_dp->pps.backlight_on_delay < 260)\n"
        "\t\t\tintel_dp->pps.backlight_on_delay = 260;\n"
        "\t\tif (intel_dp->pps.backlight_off_delay < 120)\n"
        "\t\t\tintel_dp->pps.backlight_off_delay = 120;\n"
        "\t}\n"
    )
    assert dly25_old in s25, "intel_pps.c pps_init_delays needle not found"
    s25 = s25.replace(dly25_old, dly25_new, 1)
    open(p25, "w", encoding="utf-8", newline="\n").write(s25)
    print("Patched drivers/gpu/drm/i915/display/intel_pps.c (respect brightness==0 on resume + anti-white-flash delays)")

# 26-31) AtomISP Phase 3: expose BOTH Rear (ov2680 -> /dev/video0) and Front (gc0310 -> /dev/video1)
#        for Android camera.x86.so, fix VIDIOC_ENUM_FRAMEINTERVALS & G_PARM (30/15 FPS instead of 1 FPS),
#        and tune ISP2400 default white balance to remove raw Bayer green cast.

# 26) atomisp_subdev.h: add vdev_front + pad_front to struct atomisp_video_pipe
p26 = "drivers/staging/media/atomisp/pci/atomisp_subdev.h"
s26 = open(p26, "r", encoding="utf-8").read()
if "TR10RS1_DUAL_VIDEO_NODES" not in s26:
    h26_old = (
        "struct atomisp_video_pipe {\n"
        "\tstruct video_device vdev;\n"
        "\tenum v4l2_buf_type type;\n"
        "\tstruct media_pad pad;\n"
    )
    h26_new = (
        "struct atomisp_video_pipe {\n"
        "\tstruct video_device vdev;\n"
        "\t/* TR10RS1_DUAL_VIDEO_NODES: secondary /dev/video1 node for front camera (port 0) */\n"
        "\tstruct video_device vdev_front;\n"
        "\tenum v4l2_buf_type type;\n"
        "\tstruct media_pad pad;\n"
        "\tstruct media_pad pad_front;\n"
    )
    assert h26_old in s26, "atomisp_subdev.h video_pipe needle not found"
    s26 = s26.replace(h26_old, h26_new, 1)
    open(p26, "w", encoding="utf-8", newline="\n").write(s26)
    print("Patched drivers/staging/media/atomisp/pci/atomisp_subdev.h (vdev_front)")

# 26b) atomisp_internal.h: declare atomisp_select_vdev_input() shared by fops & ioctl
p26b = "drivers/staging/media/atomisp/pci/atomisp_internal.h"
s26b = open(p26b, "r", encoding="utf-8").read()
if "atomisp_select_vdev_input" not in s26b:
    h26b_old = "extern struct device *atomisp_dev;\n\n#endif /* __ATOMISP_INTERNAL_H__ */"
    h26b_new = (
        "extern struct device *atomisp_dev;\n\n"
        "int atomisp_select_vdev_input(struct video_device *vdev);\n\n"
        "#endif /* __ATOMISP_INTERNAL_H__ */"
    )
    assert h26b_old in s26b, "atomisp_internal.h EOF needle not found"
    s26b = s26b.replace(h26b_old, h26b_new, 1)
    open(p26b, "w", encoding="utf-8", newline="\n").write(s26b)
    print("Patched drivers/staging/media/atomisp/pci/atomisp_internal.h (atomisp_select_vdev_input)")

# 27) atomisp_cmd.c: resolve atomisp_video_pipe via video_get_drvdata(dev) so both vdev & vdev_front work
p27 = "drivers/staging/media/atomisp/pci/atomisp_cmd.c"
s27 = open(p27, "r", encoding="utf-8").read()
if "TR10RS1_DUAL_VIDEO_NODES" not in s27:
    c27_old = (
        "struct atomisp_video_pipe *atomisp_to_video_pipe(struct video_device *dev)\n"
        "{\n"
        "\treturn (struct atomisp_video_pipe *)\n"
        "\t       container_of(dev, struct atomisp_video_pipe, vdev);\n"
        "}"
    )
    c27_new = (
        "struct atomisp_video_pipe *atomisp_to_video_pipe(struct video_device *dev)\n"
        "{\n"
        "\t/* TR10RS1_DUAL_VIDEO_NODES: support both vdev (/dev/video0) and vdev_front (/dev/video1) */\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(dev);\n\n"
        "\treturn &isp->asd.video_out;\n"
        "}"
    )
    assert c27_old in s27, "atomisp_cmd.c atomisp_to_video_pipe needle not found"
    s27 = s27.replace(c27_old, c27_new, 1)
    open(p27, "w", encoding="utf-8", newline="\n").write(s27)
    print("Patched drivers/staging/media/atomisp/pci/atomisp_cmd.c (video_get_drvdata pipe lookup)")

# 28a) atomisp_subdev.c: bind vb_queue to vdev_front too
p28a = "drivers/staging/media/atomisp/pci/atomisp_subdev.c"
s28a = open(p28a, "r", encoding="utf-8").read()
if "TR10RS1_DUAL_VIDEO_NODES" not in s28a:
    sd28_old = (
        "\tpipe->vdev.queue = &pipe->vb_queue;\n"
        "\tpipe->vdev.queue->lock = &pipe->vb_queue_mutex;\n"
    )
    sd28_new = (
        "\tpipe->vdev.queue = &pipe->vb_queue;\n"
        "\t/* TR10RS1_DUAL_VIDEO_NODES */\n"
        "\tpipe->vdev_front.queue = &pipe->vb_queue;\n"
        "\tpipe->vdev.queue->lock = &pipe->vb_queue_mutex;\n"
    )
    assert sd28_old in s28a, "atomisp_subdev.c vdev.queue needle not found"
    s28a = s28a.replace(sd28_old, sd28_new, 1)
    open(p28a, "w", encoding="utf-8", newline="\n").write(s28a)
    print("Patched drivers/staging/media/atomisp/pci/atomisp_subdev.c (vdev_front.queue)")

# 28b) atomisp_v4l2.c: init, register (/dev/video1 when 2 raw cameras exist), and unregister vdev_front
p28b = "drivers/staging/media/atomisp/pci/atomisp_v4l2.c"
s28b = open(p28b, "r", encoding="utf-8").read()
if "TR10RS1_DUAL_VIDEO_NODES" not in s28b:
    vi28_old = (
        "\tvideo->vdev.release = video_device_release_empty;\n"
        "\tvideo_set_drvdata(&video->vdev, video->isp);\n\n"
        "\treturn 0;\n"
    )
    vi28_new = (
        "\tvideo->vdev.release = video_device_release_empty;\n"
        "\tvideo_set_drvdata(&video->vdev, video->isp);\n\n"
        "\t/* TR10RS1_DUAL_VIDEO_NODES: initialize secondary /dev/video1 node for front sensor */\n"
        "\tvideo->pad_front.flags = MEDIA_PAD_FL_SINK;\n"
        "\tret = media_entity_pads_init(&video->vdev_front.entity, 1, &video->pad_front);\n"
        "\tif (ret < 0)\n"
        "\t\treturn ret;\n"
        "\tstrscpy(video->vdev_front.name, \"ATOMISP video front\", sizeof(video->vdev_front.name));\n"
        "\tvideo->vdev_front.fops = &atomisp_fops;\n"
        "\tvideo->vdev_front.ioctl_ops = &atomisp_ioctl_ops;\n"
        "\tvideo->vdev_front.lock = &video->isp->mutex;\n"
        "\tvideo->vdev_front.release = video_device_release_empty;\n"
        "\tvideo_set_drvdata(&video->vdev_front, video->isp);\n\n"
        "\treturn 0;\n"
    )
    assert vi28_old in s28b, "atomisp_v4l2.c video_init needle not found"
    s28b = s28b.replace(vi28_old, vi28_new, 1)

    vu28_old = (
        "\tif (video_is_registered(&video->vdev)) {\n"
        "\t\tmedia_entity_cleanup(&video->vdev.entity);\n"
        "\t\tvideo_unregister_device(&video->vdev);\n"
        "\t}\n"
    )
    vu28_new = (
        "\tif (video_is_registered(&video->vdev_front)) {\n"
        "\t\tmedia_entity_cleanup(&video->vdev_front.entity);\n"
        "\t\tvideo_unregister_device(&video->vdev_front);\n"
        "\t}\n"
        "\tif (video_is_registered(&video->vdev)) {\n"
        "\t\tmedia_entity_cleanup(&video->vdev.entity);\n"
        "\t\tvideo_unregister_device(&video->vdev);\n"
        "\t}\n"
    )
    assert vu28_old in s28b, "atomisp_v4l2.c video_unregister needle not found"
    s28b = s28b.replace(vu28_old, vu28_new, 1)

    vr28_old = (
        "\terr = media_create_pad_link(&isp->asd.subdev.entity, ATOMISP_SUBDEV_PAD_SOURCE,\n"
        "\t\t\t\t    &isp->asd.video_out.vdev.entity, 0, 0);\n"
        "\tif (err)\n"
        "\t\treturn err;\n"
    )
    vr28_new = (
        "\terr = media_create_pad_link(&isp->asd.subdev.entity, ATOMISP_SUBDEV_PAD_SOURCE,\n"
        "\t\t\t\t    &isp->asd.video_out.vdev.entity, 0, 0);\n"
        "\tif (err)\n"
        "\t\treturn err;\n\n"
        "\tif (isp->input_cnt >= 2 && isp->inputs[1].type == RAW_CAMERA) {\n"
        "\t\tisp->asd.video_out.vdev_front.v4l2_dev = &isp->v4l2_dev;\n"
        "\t\tisp->asd.video_out.vdev_front.device_caps = V4L2_CAP_VIDEO_CAPTURE | V4L2_CAP_STREAMING;\n"
        "\t\terr = video_register_device(&isp->asd.video_out.vdev_front, VFL_TYPE_VIDEO, -1);\n"
        "\t\tif (err)\n"
        "\t\t\treturn err;\n"
        "\t\terr = media_create_pad_link(&isp->asd.subdev.entity, ATOMISP_SUBDEV_PAD_SOURCE,\n"
        "\t\t\t\t\t    &isp->asd.video_out.vdev_front.entity, 0, 0);\n"
        "\t\tif (err)\n"
        "\t\t\treturn err;\n"
        "\t\tdev_info(isp->dev, \"TR10RS1: registered dual V4L2 nodes /dev/video%d (rear) + /dev/video%d (front)\\n\",\n"
        "\t\t\t isp->asd.video_out.vdev.num, isp->asd.video_out.vdev_front.num);\n"
        "\t}\n"
    )
    assert vr28_old in s28b, "atomisp_v4l2.c register_device_nodes needle not found"
    s28b = s28b.replace(vr28_old, vr28_new, 1)
    open(p28b, "w", encoding="utf-8", newline="\n").write(s28b)
    print("Patched drivers/staging/media/atomisp/pci/atomisp_v4l2.c (dual nodes)")

# 29) atomisp_fops.c: ref-counted multi-open (so cameraserver holding /dev/video0 never blocks /dev/video1)
#     + atomisp_select_vdev_input()
p29 = "drivers/staging/media/atomisp/pci/atomisp_fops.c"
s29 = open(p29, "r", encoding="utf-8").read()
if "TR10RS1_DUAL_VIDEO_NODES" not in s29:
    sel29_old = "static int atomisp_open(struct file *file)\n"
    sel29_new = (
        "/* TR10RS1_DUAL_VIDEO_NODES: switch active sensor to match /dev/video0 (rear, port 1) or /dev/video1 (front, port 0) */\n"
        "int atomisp_select_vdev_input(struct video_device *vdev)\n"
        "{\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n"
        "\tstruct atomisp_video_pipe *pipe = atomisp_to_video_pipe(vdev);\n"
        "\tstruct atomisp_sub_device *asd = pipe->asd;\n"
        "\tunsigned int want_port = (vdev == &pipe->vdev_front) ? 0 : 1;\n"
        "\tunsigned int target = 0, idx;\n"
        "\tstruct v4l2_rect clear_compose = {0};\n"
        "\tint ret;\n\n"
        "\tif (!isp->input_cnt)\n"
        "\t\treturn -EINVAL;\n\n"
        "\tfor (idx = 0; idx < isp->input_cnt; idx++) {\n"
        "\t\tif (isp->inputs[idx].type == RAW_CAMERA && isp->inputs[idx].port == want_port) {\n"
        "\t\t\ttarget = idx;\n"
        "\t\t\tbreak;\n"
        "\t\t}\n"
        "\t}\n\n"
        "\tif (!isp->inputs[target].camera)\n"
        "\t\treturn -EINVAL;\n\n"
        "\tif (asd->input_curr == target && isp->inputs[target].asd == asd)\n"
        "\t\treturn 0;\n\n"
        "\tif (vb2_is_busy(&pipe->vb_queue) || asd->streaming)\n"
        "\t\treturn -EBUSY;\n\n"
        "\tif (isp->inputs[asd->input_curr].asd == asd) {\n"
        "\t\tret = v4l2_subdev_call(isp->inputs[asd->input_curr].camera,\n"
        "\t\t\t\t       core, s_power, 0);\n"
        "\t\tif (ret && ret != -ENOIOCTLCMD)\n"
        "\t\t\tdev_warn(isp->dev, \"Failed to power-off sensor %u (%d)\\n\",\n"
        "\t\t\t\t asd->input_curr, ret);\n"
        "\t\tisp->inputs[asd->input_curr].asd = NULL;\n"
        "\t}\n\n"
        "\tret = v4l2_subdev_call(isp->inputs[target].camera, core, s_power, 1);\n"
        "\tif (ret && ret != -ENOIOCTLCMD) {\n"
        "\t\tdev_err(isp->dev, \"Failed to power-on sensor %u (%d)\\n\", target, ret);\n"
        "\t\treturn ret;\n"
        "\t}\n\n"
        "\tasd->input_curr = target;\n"
        "\tisp->inputs[target].asd = asd;\n"
        "\tpipe->pix.sizeimage = 0;\n"
        "\tatomisp_subdev_set_selection(&asd->subdev, NULL,\n"
        "\t\t\t\t     V4L2_SUBDEV_FORMAT_ACTIVE,\n"
        "\t\t\t\t     ATOMISP_SUBDEV_PAD_SOURCE,\n"
        "\t\t\t\t     V4L2_SEL_TGT_COMPOSE, 0,\n"
        "\t\t\t\t     &clear_compose);\n"
        "\tatomisp_update_run_mode(asd);\n"
        "\tv4l2_subdev_call(isp->inputs[target].camera, video, s_routing, 0, 0, 0);\n"
        "\treturn 0;\n"
        "}\n\n"
        "static int atomisp_open(struct file *file)\n"
    )
    assert sel29_old in s29, "atomisp_fops.c atomisp_open header needle not found"
    s29 = s29.replace(sel29_old, sel29_new, 1)

    mo29_old = (
        "\t/*\n"
        "\t * atomisp does not allow multiple open\n"
        "\t */\n"
        "\tif (pipe->users) {\n"
        "\t\tdev_dbg(isp->dev, \"video node already opened\\n\");\n"
        "\t\tmutex_unlock(&isp->mutex);\n"
        "\t\treturn -EBUSY;\n"
        "\t}\n"
    )
    mo29_new = (
        "\t/* TR10RS1: allow non-streaming multi-open so idle /dev/video0 fd never blocks /dev/video1 */\n"
        "\tif (pipe->users) {\n"
        "\t\tif (!vb2_is_busy(&pipe->vb_queue) && !asd->streaming) {\n"
        "\t\t\tret = atomisp_select_vdev_input(vdev);\n"
        "\t\t\tif (ret)\n"
        "\t\t\t\tgoto error;\n"
        "\t\t}\n"
        "\t\tpipe->users++;\n"
        "\t\tmutex_unlock(&isp->mutex);\n"
        "\t\treturn 0;\n"
        "\t}\n"
    )
    assert mo29_old in s29, "atomisp_fops.c pipe->users check needle not found"
    s29 = s29.replace(mo29_old, mo29_new, 1)

    op29_old = (
        "\tatomisp_subdev_init_struct(asd);\n"
        "\t/* Ensure that a mode is set */\n"
        "\tv4l2_ctrl_s_ctrl(asd->run_mode, ATOMISP_RUN_MODE_PREVIEW);\n\n"
        "\tpipe->users++;\n"
    )
    op29_new = (
        "\tatomisp_subdev_init_struct(asd);\n"
        "\t/* Ensure that a mode is set */\n"
        "\tv4l2_ctrl_s_ctrl(asd->run_mode, ATOMISP_RUN_MODE_PREVIEW);\n\n"
        "\tret = atomisp_select_vdev_input(vdev);\n"
        "\tif (ret)\n"
        "\t\tgoto css_error;\n\n"
        "\tpipe->users++;\n"
    )
    assert op29_old in s29, "atomisp_fops.c atomisp_open needle not found"
    s29 = s29.replace(op29_old, op29_new, 1)

    rel29_old = "\tpipe->users--;\n\n\t/*"
    rel29_new = (
        "\tpipe->users--;\n"
        "\tif (pipe->users > 0) {\n"
        "\t\t/* Power off the closed node's sensor if idle so front LED turns off immediately */\n"
        "\t\tif (!vb2_is_busy(&pipe->vb_queue) && !asd->streaming) {\n"
        "\t\t\tunsigned int closed_port = (vdev == &pipe->vdev_front) ? 0 : 1;\n\n"
        "\t\t\tif (isp->inputs[asd->input_curr].asd == asd &&\n"
        "\t\t\t    isp->inputs[asd->input_curr].port == closed_port) {\n"
        "\t\t\t\tret = v4l2_subdev_call(isp->inputs[asd->input_curr].camera,\n"
        "\t\t\t\t\t\t       core, s_power, 0);\n"
        "\t\t\t\tif (ret && ret != -ENOIOCTLCMD)\n"
        "\t\t\t\t\tdev_warn(isp->dev, \"Failed to power-off sensor on release\\n\");\n"
        "\t\t\t\tisp->inputs[asd->input_curr].asd = NULL;\n"
        "\t\t\t}\n"
        "\t\t}\n"
        "\t\tmutex_unlock(&isp->mutex);\n"
        "\t\treturn 0;\n"
        "\t}\n\n"
        "\t/*"
    )
    assert rel29_old in s29, "atomisp_fops.c atomisp_release needle not found"
    s29 = s29.replace(rel29_old, rel29_new, 1)
    open(p29, "w", encoding="utf-8", newline="\n").write(s29)
    print("Patched drivers/staging/media/atomisp/pci/atomisp_fops.c (multi-open + per-node select)")

# 30) atomisp_ioctl.c: ensure active sensor matches vdev on all format/enum/parm ioctls,
#     fix VIDIOC_ENUM_FRAMEINTERVALS (proper mbus code + g_frame_interval/30fps fallback),
#     and populate timeperframe in VIDIOC_G_PARM so Android camera.x86.so stops falling back to 1 FPS!
p30 = "drivers/staging/media/atomisp/pci/atomisp_ioctl.c"
s30 = open(p30, "r", encoding="utf-8").read()
if "TR10RS1_FPS_INTERVALS" not in s30:
    sf30_old = (
        "static int atomisp_s_fmt_cap(struct file *file, void *fh,\n"
        "\t\t\t     struct v4l2_format *f)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n\n"
        "\treturn atomisp_set_fmt(vdev, f);\n"
        "}"
    )
    sf30_new = (
        "static int atomisp_s_fmt_cap(struct file *file, void *fh,\n"
        "\t\t\t     struct v4l2_format *f)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tint ret;\n\n"
        "\tret = atomisp_select_vdev_input(vdev);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\treturn atomisp_set_fmt(vdev, f);\n"
        "}"
    )
    assert sf30_old in s30, "atomisp_ioctl.c s_fmt_cap needle not found"
    s30 = s30.replace(sf30_old, sf30_new, 1)

    ef30_old = (
        "static int atomisp_enum_framesizes(struct file *file, void *priv,\n"
        "\t\t\t\t   struct v4l2_frmsizeenum *fsize)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n"
        "\tstruct atomisp_sub_device *asd = atomisp_to_video_pipe(vdev)->asd;\n"
        "\tstruct atomisp_input_subdev *input = &isp->inputs[asd->input_curr];\n"
        "\tstruct v4l2_subdev_frame_size_enum fse = {\n"
        "\t\t.index = fsize->index,\n"
        "\t\t.which = V4L2_SUBDEV_FORMAT_ACTIVE,\n"
        "\t\t.code = input->code,\n"
        "\t};\n"
        "\tint ret;\n"
    )
    ef30_new = (
        "static int atomisp_enum_framesizes(struct file *file, void *priv,\n"
        "\t\t\t\t   struct v4l2_frmsizeenum *fsize)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n"
        "\tstruct atomisp_sub_device *asd = atomisp_to_video_pipe(vdev)->asd;\n"
        "\tstruct atomisp_input_subdev *input;\n"
        "\tstruct v4l2_subdev_frame_size_enum fse = {\n"
        "\t\t.index = fsize->index,\n"
        "\t\t.which = V4L2_SUBDEV_FORMAT_ACTIVE,\n"
        "\t};\n"
        "\tint ret;\n\n"
        "\tret = atomisp_select_vdev_input(vdev);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\tinput = &isp->inputs[asd->input_curr];\n"
        "\tfse.code = input->code;\n"
    )
    assert ef30_old in s30, "atomisp_ioctl.c enum_framesizes needle not found"
    s30 = s30.replace(ef30_old, ef30_new, 1)

    fi30_old = (
        "static int atomisp_enum_frameintervals(struct file *file, void *priv,\n"
        "\t\t\t\t       struct v4l2_frmivalenum *fival)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n"
        "\tstruct atomisp_sub_device *asd = atomisp_to_video_pipe(vdev)->asd;\n"
        "\tstruct v4l2_subdev_frame_interval_enum fie = {\n"
        "\t\t.code\t= atomisp_in_fmt_conv[0].code,\n"
        "\t\t.index = fival->index,\n"
        "\t\t.width = fival->width,\n"
        "\t\t.height = fival->height,\n"
        "\t\t.which = V4L2_SUBDEV_FORMAT_ACTIVE,\n"
        "\t};\n"
        "\tint ret;\n\n"
        "\tret = v4l2_subdev_call(isp->inputs[asd->input_curr].camera,\n"
        "\t\t\t       pad, enum_frame_interval, NULL,\n"
        "\t\t\t       &fie);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\tfival->type = V4L2_FRMIVAL_TYPE_DISCRETE;\n"
        "\tfival->discrete = fie.interval;\n\n"
        "\treturn ret;\n"
        "}"
    )
    fi30_new = (
        "/* TR10RS1_FPS_INTERVALS: report real sensor FPS (30/15) so Android camera.x86.so never drops to 1 FPS */\n"
        "static int atomisp_enum_frameintervals(struct file *file, void *priv,\n"
        "\t\t\t\t       struct v4l2_frmivalenum *fival)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n"
        "\tstruct atomisp_sub_device *asd = atomisp_to_video_pipe(vdev)->asd;\n"
        "\tstruct atomisp_input_subdev *input;\n"
        "\tstruct v4l2_subdev_frame_interval_enum fie = {\n"
        "\t\t.index = fival->index,\n"
        "\t\t.width = fival->width,\n"
        "\t\t.height = fival->height,\n"
        "\t\t.which = V4L2_SUBDEV_FORMAT_ACTIVE,\n"
        "\t};\n"
        "\tstruct v4l2_subdev_frame_interval fi = { 0 };\n"
        "\tint ret;\n\n"
        "\tret = atomisp_select_vdev_input(vdev);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\tinput = &isp->inputs[asd->input_curr];\n"
        "\tfie.code = input->code ? input->code : atomisp_in_fmt_conv[0].code;\n\n"
        "\tret = v4l2_subdev_call(input->camera, pad, enum_frame_interval, NULL, &fie);\n"
        "\tif (!ret) {\n"
        "\t\tfival->type = V4L2_FRMIVAL_TYPE_DISCRETE;\n"
        "\t\tfival->discrete = fie.interval;\n"
        "\t\treturn 0;\n"
        "\t}\n\n"
        "\tif (fival->index > 0)\n"
        "\t\treturn -EINVAL;\n\n"
        "\tret = v4l2_subdev_call(input->camera, video, g_frame_interval, &fi);\n"
        "\tfival->type = V4L2_FRMIVAL_TYPE_DISCRETE;\n"
        "\tif (!ret && fi.interval.numerator && fi.interval.denominator) {\n"
        "\t\tfival->discrete = fi.interval;\n"
        "\t} else {\n"
        "\t\tfival->discrete.numerator = 1;\n"
        "\t\tfival->discrete.denominator = 30;\n"
        "\t}\n"
        "\treturn 0;\n"
        "}"
    )
    assert fi30_old in s30, "atomisp_ioctl.c enum_frameintervals needle not found"
    s30 = s30.replace(fi30_old, fi30_new, 1)

    efc30_old = "\tcamera = isp->inputs[asd->input_curr].camera;\n"
    efc30_new = (
        "\trval = atomisp_select_vdev_input(vdev);\n"
        "\tif (rval)\n"
        "\t\treturn rval;\n\n"
        "\tcamera = isp->inputs[asd->input_curr].camera;\n"
    )
    assert efc30_old in s30, "atomisp_ioctl.c enum_fmt_cap needle not found"
    s30 = s30.replace(efc30_old, efc30_new, 1)

    tf30_old = (
        "static int atomisp_try_fmt_cap(struct file *file, void *fh,\n"
        "\t\t\t       struct v4l2_format *f)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n\n"
        "\treturn atomisp_try_fmt(isp, &f->fmt.pix, NULL, NULL);\n"
        "}"
    )
    tf30_new = (
        "static int atomisp_try_fmt_cap(struct file *file, void *fh,\n"
        "\t\t\t       struct v4l2_format *f)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n"
        "\tint ret;\n\n"
        "\tret = atomisp_select_vdev_input(vdev);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\treturn atomisp_try_fmt(isp, &f->fmt.pix, NULL, NULL);\n"
        "}"
    )
    assert tf30_old in s30, "atomisp_ioctl.c try_fmt_cap needle not found"
    s30 = s30.replace(tf30_old, tf30_new, 1)

    gf30_old = (
        "static int atomisp_g_fmt_cap(struct file *file, void *fh,\n"
        "\t\t\t     struct v4l2_format *f)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_video_pipe *pipe;\n\n"
        "\tpipe = atomisp_to_video_pipe(vdev);\n"
    )
    gf30_new = (
        "static int atomisp_g_fmt_cap(struct file *file, void *fh,\n"
        "\t\t\t     struct v4l2_format *f)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_video_pipe *pipe;\n"
        "\tint ret;\n\n"
        "\tret = atomisp_select_vdev_input(vdev);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\tpipe = atomisp_to_video_pipe(vdev);\n"
    )
    assert gf30_old in s30, "atomisp_ioctl.c g_fmt_cap needle not found"
    s30 = s30.replace(gf30_old, gf30_new, 1)

    gp30_old = (
        "static int atomisp_g_parm(struct file *file, void *fh,\n"
        "\t\t\t  struct v4l2_streamparm *parm)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_sub_device *asd = atomisp_to_video_pipe(vdev)->asd;\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n\n"
        "\tif (parm->type != V4L2_BUF_TYPE_VIDEO_CAPTURE) {\n"
        "\t\tdev_err(isp->dev, \"unsupported v4l2 buf type\\n\");\n"
        "\t\treturn -EINVAL;\n"
        "\t}\n\n"
        "\tparm->parm.capture.capturemode = asd->run_mode->val;\n\n"
        "\treturn 0;"
    )
    gp30_new = (
        "static int atomisp_g_parm(struct file *file, void *fh,\n"
        "\t\t\t  struct v4l2_streamparm *parm)\n"
        "{\n"
        "\tstruct video_device *vdev = video_devdata(file);\n"
        "\tstruct atomisp_sub_device *asd = atomisp_to_video_pipe(vdev)->asd;\n"
        "\tstruct atomisp_device *isp = video_get_drvdata(vdev);\n"
        "\tint ret;\n\n"
        "\tif (parm->type != V4L2_BUF_TYPE_VIDEO_CAPTURE) {\n"
        "\t\tdev_err(isp->dev, \"unsupported v4l2 buf type\\n\");\n"
        "\t\treturn -EINVAL;\n"
        "\t}\n\n"
        "\tret = atomisp_select_vdev_input(vdev);\n"
        "\tif (ret)\n"
        "\t\treturn ret;\n\n"
        "\tparm->parm.capture.capturemode = asd->run_mode->val;\n"
        "\t{\n"
        "\t\tstruct v4l2_subdev_frame_interval fi = { 0 };\n"
        "\t\tif (!v4l2_subdev_call(isp->inputs[asd->input_curr].camera,\n"
        "\t\t\t\t      video, g_frame_interval, &fi) &&\n"
        "\t\t    fi.interval.numerator && fi.interval.denominator) {\n"
        "\t\t\tparm->parm.capture.timeperframe = fi.interval;\n"
        "\t\t} else {\n"
        "\t\t\tparm->parm.capture.timeperframe.numerator = 1;\n"
        "\t\t\tparm->parm.capture.timeperframe.denominator = 30;\n"
        "\t\t}\n"
        "\t}\n\n"
        "\treturn 0;"
    )
    assert gp30_old in s30, "atomisp_ioctl.c g_parm needle not found"
    s30 = s30.replace(gp30_old, gp30_new, 1)

    sp30_old = "\tasd->high_speed_mode = false;\n\tswitch (parm->parm.capture.capturemode) {"
    sp30_new = (
        "\trval = atomisp_select_vdev_input(vdev);\n"
        "\tif (rval)\n"
        "\t\treturn rval;\n\n"
        "\tasd->high_speed_mode = false;\n"
        "\tswitch (parm->parm.capture.capturemode) {"
    )
    assert sp30_old in s30, "atomisp_ioctl.c s_parm needle not found"
    s30 = s30.replace(sp30_old, sp30_new, 1)
    open(p30, "w", encoding="utf-8", newline="\n").write(s30)
    print("Patched drivers/staging/media/atomisp/pci/atomisp_ioctl.c (per-node select + enum_frameintervals + g_parm FPS)")

# 31) ISP2400 default white balance (ia_css_wb.host.c): compensate raw Bayer green cast in hardware
p31 = "drivers/staging/media/atomisp/pci/isp/kernels/wb/wb_1.0/ia_css_wb.host.c"
s31 = open(p31, "r", encoding="utf-8").read()
if "TR10RS1_WB_TUNING" not in s31:
    wb31_old = (
        "const struct ia_css_wb_config default_wb_config = {\n"
        "\t1,\n"
        "\t32768,\n"
        "\t32768,\n"
        "\t32768,\n"
        "\t32768\n"
        "};"
    )
    wb31_new = (
        "/* TR10RS1_WB_TUNING: neutralize raw Bayer green/cool cast (gr=1.0, r=1.54, b=1.42, gb=1.0) */\n"
        "const struct ia_css_wb_config default_wb_config = {\n"
        "\t1,\n"
        "\t32768,\n"
        "\t50500,\n"
        "\t46500,\n"
        "\t32768\n"
        "};"
    )
    assert wb31_old in s31, "ia_css_wb.host.c default_wb_config needle not found"
    s31 = s31.replace(wb31_old, wb31_new, 1)
    open(p31, "w", encoding="utf-8", newline="\n").write(s31)
    print("Patched drivers/staging/media/atomisp/pci/isp/kernels/wb/wb_1.0/ia_css_wb.host.c (AWB balance)")

# 31b) ISP2400 MACC chroma saturation (ia_css_macc_table.host.c + ia_css_macc1_5_table.host.c):
#      Upstream defaults to 1.0x identity (4096 / 8192) leaving raw Bayer output washed-out/grayish.
#      Boost UV chroma diagonal to 1.65x (6758 in s1.12, 13517 in s2.13) in ISP hardware (0% CPU).
p31b = "drivers/staging/media/atomisp/pci/isp/kernels/macc/macc_1.0/ia_css_macc_table.host.c"
s31b = open(p31b, "r", encoding="utf-8").read()
if "TR10RS1_MACC_SAT" not in s31b:
    assert "8192, 0, 0, 8192" in s31b and "4096, 0, 0, 4096" in s31b, "ia_css_macc_table.host.c needle not found"
    s31b = s31b.replace(
        "const struct ia_css_macc_table default_macc_table = {",
        "/* TR10RS1_MACC_SAT: 1.65x hardware chroma saturation */\nconst struct ia_css_macc_table default_macc_table = {",
        1,
    )
    s31b = s31b.replace("8192, 0, 0, 8192", "13517, 0, 0, 13517")
    s31b = s31b.replace("4096, 0, 0, 4096", "6758, 0, 0, 6758")
    open(p31b, "w", encoding="utf-8", newline="\n").write(s31b)
    print("Patched drivers/staging/media/atomisp/pci/isp/kernels/macc/macc_1.0/ia_css_macc_table.host.c (1.65x saturation)")

p31c = "drivers/staging/media/atomisp/pci/isp/kernels/macc/macc1_5/ia_css_macc1_5_table.host.c"
s31c = open(p31c, "r", encoding="utf-8").read()
if "TR10RS1_MACC_SAT" not in s31c:
    assert "4096, 0, 0, 4096" in s31c, "ia_css_macc1_5_table.host.c needle not found"
    s31c = s31c.replace(
        "const struct ia_css_macc1_5_table default_macc1_5_table = {",
        "/* TR10RS1_MACC_SAT: 1.65x hardware chroma saturation */\nconst struct ia_css_macc1_5_table default_macc1_5_table = {",
        1,
    )
    s31c = s31c.replace("4096, 0, 0, 4096", "6758, 0, 0, 6758")
    open(p31c, "w", encoding="utf-8", newline="\n").write(s31c)
    print("Patched drivers/staging/media/atomisp/pci/isp/kernels/macc/macc1_5/ia_css_macc1_5_table.host.c (1.65x saturation)")

# 32) AtomISP HMM allocator (hmm_bo.c): alloc_pages_bulk_array() skips page-cache reclaim in 6.6
#     and fails when MemFree is low (~19MB) despite ~450MB MemAvailable on 1GB RAM TR10RS1.
#     Use GFP_KERNEL + alloc_page() reclaim loop fallback for any remaining pages.
p32 = "drivers/staging/media/atomisp/pci/hmm/hmm_bo.c"
s32 = open(p32, "r", encoding="utf-8").read()
if "TR10RS1_HMM_RECLAIM" not in s32:
    hm32_old = (
        "static int alloc_private_pages(struct hmm_buffer_object *bo)\n"
        "{\n"
        "\tconst gfp_t gfp = __GFP_NOWARN | __GFP_RECLAIM | __GFP_FS;\n"
        "\tint ret;\n\n"
        "\tret = alloc_pages_bulk_array(gfp, bo->pgnr, bo->pages);\n"
        "\tif (ret != bo->pgnr) {\n"
        "\t\tfree_pages_bulk_array(ret, bo->pages);\n"
        "\t\tdev_err(atomisp_dev, \"alloc_pages_bulk_array() failed\\n\");\n"
        "\t\treturn -ENOMEM;\n"
        "\t}\n"
    )
    hm32_new = (
        "static int alloc_private_pages(struct hmm_buffer_object *bo)\n"
        "{\n"
        "\t/* TR10RS1_HMM_RECLAIM: use GFP_KERNEL + alloc_page() fallback so page cache is reclaimed on 1GB RAM */\n"
        "\tconst gfp_t gfp = GFP_KERNEL | __GFP_NOWARN;\n"
        "\tunsigned long filled;\n"
        "\tint ret;\n\n"
        "\tfilled = alloc_pages_bulk_array(gfp, bo->pgnr, bo->pages);\n"
        "\twhile (filled < bo->pgnr) {\n"
        "\t\tbo->pages[filled] = alloc_page(gfp);\n"
        "\t\tif (!bo->pages[filled]) {\n"
        "\t\t\tfree_pages_bulk_array(filled, bo->pages);\n"
        "\t\t\tdev_err(atomisp_dev, \"alloc_pages_bulk_array() failed (%lu/%u)\\n\",\n"
        "\t\t\t\tfilled, (unsigned int)bo->pgnr);\n"
        "\t\t\treturn -ENOMEM;\n"
        "\t\t}\n"
        "\t\tfilled++;\n"
        "\t}\n"
    )
    assert hm32_old in s32, "hmm_bo.c alloc_private_pages needle not found"
    s32 = s32.replace(hm32_old, hm32_new, 1)
    open(p32, "w", encoding="utf-8", newline="\n").write(s32)
    print("Patched drivers/staging/media/atomisp/pci/hmm/hmm_bo.c (GFP_KERNEL + alloc_page reclaim fallback)")

# 33) soc_button_array.c: skip invalid PNP0C40 home button (acpi_index 1, SUS GPIO 21) on TR10RS1.
#     SUS GPIO 21 is an alt-mux pin (mux:1) floating low; creating gpio-keys.2.auto (KEY_LEFTMETA / event6)
#     causes Android EventHub (EPOLLWAKEUP) to abort s2idle repeatedly. Volume +/- (index 2/3) and
#     power button (axp20x-pek / LNXPWRBN) remain unaffected.
p33 = "drivers/input/misc/soc_button_array.c"
s33 = open(p33, "r", encoding="utf-8").read()
if "TR10RS1_SKIP_INVALID_HOME_BTN" not in s33:
    wk33_old = (
        "static const struct dmi_system_id dmi_invalid_acpi_index[] = {\n"
        "\t{\n"
    )
    wk33_new = (
        "static const struct dmi_system_id dmi_invalid_acpi_index[] = {\n"
        "\t{\n"
        "\t\t/* TR10RS1_SKIP_INVALID_HOME_BTN: PNP0C40 home (acpi_index 1, SUS GPIO 21) is bogus mux:1 */\n"
        "\t\t.matches = {\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_SYS_VENDOR, \"Intel Corporation\"),\n"
        "\t\t\tDMI_EXACT_MATCH(DMI_PRODUCT_NAME, \"BayTrail Platform\"),\n"
        "\t\t\tDMI_MATCH(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044\"),\n"
        "\t\t},\n"
        "\t\t.driver_data = (void *)1l,\n"
        "\t},\n"
        "\t{\n"
    )
    assert wk33_old in s33, "soc_button_array.c dmi_invalid_acpi_index needle not found"
    s33 = s33.replace(wk33_old, wk33_new, 1)
    open(p33, "w", encoding="utf-8", newline="\n").write(s33)
    print("Patched drivers/input/misc/soc_button_array.c (skip invalid PNP0C40 acpi_index 1 home button on TR10RS1)")

# 34) axp288_fuel_gauge.c: program factory TR10RS1 (RS1_TCL_8100) OCV curve (0xC0..0xDF) and fix
#     BIOS-inflated DES_CAP (7205 mAh -> 6456 mAh = 0x91 0x52) without overwriting lower auto-learned
#     capacities on aged cells, eliminating the 12-15% reboot battery percentage jump.
p34 = "drivers/power/supply/axp288_fuel_gauge.c"
s34 = open(p34, "r", encoding="utf-8").read()
if "TR10RS1_AXP288_FG_CAL" not in s34:
    fg34_old = (
        "\tret = fuel_gauge_reg_readb(info, AXP288_FG_DES_CAP1_REG);\n"
        "\tif (ret < 0)\n"
        "\t\treturn ret;\n\n"
        "\tif (!(ret & FG_DES_CAP1_VALID)) {\n"
        "\t\tdev_err(info->dev, \"axp288 not configured by firmware\\n\");\n"
        "\t\treturn -ENODEV;\n"
        "\t}\n"
    )
    fg34_new = (
        "\t/* TR10RS1_AXP288_FG_CAL: apply factory RS1_TCL_8100 OCV curve and fix BIOS 7205mAh DES_CAP */\n"
        "\tif (dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\")) {\n"
        "\t\tstatic const u8 tr10rs1_ocv[32] = {\n"
        "\t\t\t0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x02,\n"
        "\t\t\t0x02, 0x03, 0x05, 0x0c, 0x15, 0x22, 0x2f, 0x33,\n"
        "\t\t\t0x37, 0x3b, 0x3e, 0x44, 0x49, 0x4f, 0x53, 0x56,\n"
        "\t\t\t0x5c, 0x60, 0x62, 0x64, 0x64, 0x64, 0x64, 0x64,\n"
        "\t\t};\n"
        "\t\tbool ocv_updated = false, cap_updated = false;\n"
        "\t\tint idx, cur_ocv, cur_cap;\n\n"
        "\t\tfor (idx = 0; idx < 32; idx++) {\n"
        "\t\t\tcur_ocv = fuel_gauge_reg_readb(info, 0xc0 + idx);\n"
        "\t\t\tif (cur_ocv >= 0 && cur_ocv != tr10rs1_ocv[idx]) {\n"
        "\t\t\t\tfuel_gauge_reg_writeb(info, 0xc0 + idx, tr10rs1_ocv[idx]);\n"
        "\t\t\t\tocv_updated = true;\n"
        "\t\t\t}\n"
        "\t\t}\n"
        "\t\t/* Fix BIOS inflated 7205mAh (>6800mAh = 4670*1.456) or invalid DES_CAP; keep lower learned caps */\n"
        "\t\tcur_cap = fuel_gauge_read_15bit_word(info, AXP288_FG_DES_CAP1_REG);\n"
        "\t\tif (cur_cap < 0 || cur_cap > 4670) {\n"
        "\t\t\tfuel_gauge_reg_writeb(info, AXP288_FG_DES_CAP1_REG, 0x91);\n"
        "\t\t\tfuel_gauge_reg_writeb(info, AXP288_FG_DES_CAP1_REG + 1, 0x52);\n"
        "\t\t\tcap_updated = true;\n"
        "\t\t}\n"
        "\t\tif (ocv_updated || cap_updated)\n"
        "\t\t\tdev_info(info->dev,\n"
        "\t\t\t\t \"TR10RS1: calibrated AXP288 FG (ocv=%d cap=%d prev_raw=%d)\\n\",\n"
        "\t\t\t\t ocv_updated, cap_updated, cur_cap);\n"
        "\t}\n\n"
        "\tret = fuel_gauge_reg_readb(info, AXP288_FG_DES_CAP1_REG);\n"
        "\tif (ret < 0)\n"
        "\t\treturn ret;\n\n"
        "\tif (!(ret & FG_DES_CAP1_VALID)) {\n"
        "\t\tdev_err(info->dev, \"axp288 not configured by firmware\\n\");\n"
        "\t\treturn -ENODEV;\n"
        "\t}\n"
    )
    assert fg34_old in s34, "axp288_fuel_gauge.c DES_CAP1 needle not found"
    s34 = s34.replace(fg34_old, fg34_new, 1)
    upd34_old = "#define AXP288_REG_UPDATE_INTERVAL\t\t(60 * HZ)"
    upd34_new = "#define AXP288_REG_UPDATE_INTERVAL_NS\t\t(5ULL * NSEC_PER_SEC)"
    assert upd34_old in s34, "axp288_fuel_gauge.c AXP288_REG_UPDATE_INTERVAL needle not found"
    s34 = s34.replace(upd34_old, upd34_new, 1)

    inc34_old = "#include <linux/jiffies.h>\n"
    inc34_new = "#include <linux/jiffies.h>\n#include <linux/ktime.h>\n#include <linux/pm.h>\n"
    assert inc34_old in s34, "axp288_fuel_gauge.c include needle not found"
    s34 = s34.replace(inc34_old, inc34_new, 1)

    fld34_old = "\tunsigned long last_updated; /* in jiffies */"
    fld34_new = "\tu64 last_updated; /* in boottime ns (advances across s2idle/S0i3) */"
    assert fld34_old in s34, "axp288_fuel_gauge.c last_updated field needle not found"
    s34 = s34.replace(fld34_old, fld34_new, 1)

    chk34_old = "\tif (info->valid && time_before(jiffies, info->last_updated + AXP288_REG_UPDATE_INTERVAL))"
    chk34_new = "\tif (info->valid && (ktime_get_boottime_ns() - info->last_updated) < AXP288_REG_UPDATE_INTERVAL_NS)"
    assert chk34_old in s34, "axp288_fuel_gauge.c time_before needle not found"
    s34 = s34.replace(chk34_old, chk34_new, 1)

    set34_old = "\tinfo->last_updated = jiffies;"
    set34_new = "\tinfo->last_updated = ktime_get_boottime_ns();"
    assert set34_old in s34, "axp288_fuel_gauge.c last_updated assign needle not found"
    s34 = s34.replace(set34_old, set34_new, 1)

    drv34_old = (
        "static struct platform_driver axp288_fuel_gauge_driver = {\n"
        "\t.probe = axp288_fuel_gauge_probe,\n"
        "\t.id_table = axp288_fg_id_table,\n"
        "\t.driver = {\n"
        "\t\t.name = DEV_NAME,\n"
        "\t},\n"
        "};"
    )
    drv34_new = (
        "static int axp288_fuel_gauge_resume(struct device *dev)\n"
        "{\n"
        "\tstruct axp288_fg_info *info = dev_get_drvdata(dev);\n\n"
        "\tif (info) {\n"
        "\t\tmutex_lock(&info->lock);\n"
        "\t\tinfo->valid = 0;\n"
        "\t\tmutex_unlock(&info->lock);\n"
        "\t\tif (info->bat)\n"
        "\t\t\tpower_supply_changed(info->bat);\n"
        "\t}\n"
        "\treturn 0;\n"
        "}\n\n"
        "static DEFINE_SIMPLE_DEV_PM_OPS(axp288_fuel_gauge_pm_ops, NULL, axp288_fuel_gauge_resume);\n\n"
        "static struct platform_driver axp288_fuel_gauge_driver = {\n"
        "\t.probe = axp288_fuel_gauge_probe,\n"
        "\t.id_table = axp288_fg_id_table,\n"
        "\t.driver = {\n"
        "\t\t.name = DEV_NAME,\n"
        "\t\t.pm = pm_sleep_ptr(&axp288_fuel_gauge_pm_ops),\n"
        "\t},\n"
        "};"
    )
    assert drv34_old in s34, "axp288_fuel_gauge.c platform_driver needle not found"
    s34 = s34.replace(drv34_old, drv34_new, 1)

    open(p34, "w", encoding="utf-8", newline="\n").write(s34)
    print("Patched drivers/power/supply/axp288_fuel_gauge.c (TR10RS1 OCV + 6456mAh + 5s boottime + instant resume refresh)")

# 35) Keep Clang + ThinLTO for the entire kernel, but disable ThinLTO ONLY on the fragile staging
#     Intel AtomISP2400 driver & sensor modules (still compiled with Clang, just without LTO reordering).
for mk35, line35 in [
    ("drivers/staging/media/atomisp/Makefile", "\n# TR10RS1_ATOMISP_NO_LTO: keep Clang, disable ThinLTO on staging AtomISP\nccflags-remove-y += $(CC_FLAGS_LTO)\n"),
    ("drivers/staging/media/atomisp/i2c/Makefile", "\n# TR10RS1_ATOMISP_NO_LTO: keep Clang, disable ThinLTO on AtomISP sensors\nccflags-remove-y += $(CC_FLAGS_LTO)\n"),
    ("drivers/media/i2c/Makefile", "\n# TR10RS1_ATOMISP_NO_LTO: keep Clang, disable ThinLTO on OV2680\nCFLAGS_REMOVE_ov2680.o += $(CC_FLAGS_LTO)\n"),
]:
    smk = open(mk35, "r", encoding="utf-8").read()
    if "TR10RS1_ATOMISP_NO_LTO" not in smk:
        open(mk35, "w", encoding="utf-8", newline="\n").write(smk + line35)
        print(f"Patched {mk35} (disable ThinLTO only on camera module)")

# 36) sound/soc/codecs/rt5640.c: TR10RS1 factory 4.4.4 DMIC_CLK divider (idx=5 -> 0x9DA0) and
#     hardware DRC/AGC + Compressor + Noise Gate (0xB4=0xE226, 0xB5=0x23A2, 0xB6=0x3343) during
#     DMIC capture, restored to idle (0x2206/0x1F00/0x0000) when capture stops.
p36 = "sound/soc/codecs/rt5640.c"
s36 = open(p36, "r", encoding="utf-8").read()
if "TR10RS1_RT5640_DMIC_AGC" not in s36:
    inc36_old = "#include <linux/acpi.h>\n"
    inc36_new = "#include <linux/acpi.h>\n#include <linux/dmi.h>\n"
    assert inc36_old in s36, "rt5640.c include needle not found"
    s36 = s36.replace(inc36_old, inc36_new, 1)

    fn36_old = (
        "static int set_dmic_clk(struct snd_soc_dapm_widget *w,\n"
        "\tstruct snd_kcontrol *kcontrol, int event)\n"
        "{\n"
        "\tstruct snd_soc_component *component = snd_soc_dapm_to_component(w->dapm);\n"
        "\tstruct rt5640_priv *rt5640 = snd_soc_component_get_drvdata(component);\n"
        "\tint idx, rate;\n\n"
        "\trate = rt5640->sysclk / rl6231_get_pre_div(rt5640->regmap,\n"
        "\t\tRT5640_ADDA_CLK1, RT5640_I2S_PD1_SFT);\n"
        "\tidx = rl6231_calc_dmic_clk(rate);\n"
        "\tif (idx < 0)\n"
        "\t\tdev_err(component->dev, \"Failed to set DMIC clock\\n\");\n"
        "\telse\n"
        "\t\tsnd_soc_component_update_bits(component, RT5640_DMIC, RT5640_DMIC_CLK_MASK,\n"
        "\t\t\t\t\tidx << RT5640_DMIC_CLK_SFT);\n"
        "\treturn idx;\n"
        "}"
    )
    fn36_new = (
        "/* TR10RS1_RT5640_DMIC_AGC: factory DMIC_CLK (idx=5) + hardware DRC/AGC & Noise Gate on ADC */\n"
        "static int set_dmic_clk(struct snd_soc_dapm_widget *w,\n"
        "\tstruct snd_kcontrol *kcontrol, int event)\n"
        "{\n"
        "\tstruct snd_soc_component *component = snd_soc_dapm_to_component(w->dapm);\n"
        "\tstruct rt5640_priv *rt5640 = snd_soc_component_get_drvdata(component);\n"
        "\tint idx, rate;\n"
        "\tbool is_tr10rs1 = dmi_match(DMI_BIOS_VERSION, \"FHBYT10A.86A.0044 X64\");\n\n"
        "\tif (SND_SOC_DAPM_EVENT_OFF(event)) {\n"
        "\t\tif (is_tr10rs1) {\n"
        "\t\t\tsnd_soc_component_write(component, RT5640_DRC_AGC_1, 0x2206);\n"
        "\t\t\tsnd_soc_component_write(component, RT5640_DRC_AGC_2, 0x1f00);\n"
        "\t\t\tsnd_soc_component_write(component, RT5640_DRC_AGC_3, 0x0000);\n"
        "\t\t}\n"
        "\t\treturn 0;\n"
        "\t}\n\n"
        "\trate = rt5640->sysclk / rl6231_get_pre_div(rt5640->regmap,\n"
        "\t\tRT5640_ADDA_CLK1, RT5640_I2S_PD1_SFT);\n"
        "\tidx = rl6231_calc_dmic_clk(rate);\n"
        "\tif (is_tr10rs1)\n"
        "\t\tidx = 5;\n"
        "\tif (idx < 0)\n"
        "\t\tdev_err(component->dev, \"Failed to set DMIC clock\\n\");\n"
        "\telse\n"
        "\t\tsnd_soc_component_update_bits(component, RT5640_DMIC, RT5640_DMIC_CLK_MASK,\n"
        "\t\t\t\t\tidx << RT5640_DMIC_CLK_SFT);\n"
        "\tif (is_tr10rs1) {\n"
        "\t\tsnd_soc_component_write(component, RT5640_DRC_AGC_2, 0x23a2);\n"
        "\t\tsnd_soc_component_write(component, RT5640_DRC_AGC_3, 0x3343);\n"
        "\t\tsnd_soc_component_write(component, RT5640_DRC_AGC_1, 0xe226);\n"
        "\t}\n"
        "\treturn idx;\n"
        "}"
    )
    assert fn36_old in s36, "rt5640.c set_dmic_clk needle not found"
    s36 = s36.replace(fn36_old, fn36_new, 1)

    w36_old = (
        "SND_SOC_DAPM_SUPPLY(\"DMIC CLK\", SND_SOC_NOPM, 0, 0,\n"
        "\t\tset_dmic_clk, SND_SOC_DAPM_PRE_PMU),"
    )
    w36_new = (
        "SND_SOC_DAPM_SUPPLY(\"DMIC CLK\", SND_SOC_NOPM, 0, 0,\n"
        "\t\tset_dmic_clk, SND_SOC_DAPM_PRE_PMU | SND_SOC_DAPM_POST_PMD),"
    )
    assert w36_old in s36, "rt5640.c DMIC CLK widget needle not found"
    s36 = s36.replace(w36_old, w36_new, 1)
    open(p36, "w", encoding="utf-8", newline="\n").write(s36)
    print("Patched sound/soc/codecs/rt5640.c (TR10RS1 factory DMIC_CLK=5 + DRC/AGC + Hardware Noise Gate)")

# 37) RTL8723BS S0i3 silent-suspend + clean-resume fix (os_intfs.c, ioctl_cfg80211.c, mlme_linux.c):
#     - During dpm_suspend (rtw_suspend_normal), set not_indic_disco=1 and skip netif_carrier_off() /
#       cfg80211_disconnected() so ZERO RTNETLINK/NL80211 packets fire during suspend and ZERO pre-freeze
#       disconnect events wake Android ConnectivityService/GnssLocationProvider WakeLocks.
#     - On resume (rtw_resume_process_normal, Patch #9), clear not_indic_disco=0, force to_roam=0,
#       notify cfg80211_disconnected() when pwdev->connected is true (prevents -EALREADY), and wake
#       all 4 WMM TX queues (prevents EAPOL 2/4 drops).
p37c = "drivers/staging/rtl8723bs/os_dep/os_intfs.c"
s37c = open(p37c, "r", encoding="utf-8").read()
if "TR10RS1_SILENT_SUSPEND" not in s37c:
    sn37_old = (
        "static void rtw_suspend_normal(struct adapter *padapter)\n"
        "{\n"
        "\tstruct net_device *pnetdev = padapter->pnetdev;\n\n"
        "\tif (pnetdev) {\n"
        "\t\tnetif_carrier_off(pnetdev);\n"
        "\t\trtw_netif_stop_queue(pnetdev);\n"
        "\t}\n\n"
        "\trtw_suspend_free_assoc_resource(padapter);"
    )
    sn37_new = (
        "/* TR10RS1_SILENT_SUSPEND: skip netif_carrier_off & nl80211 disconnect during dpm_suspend;\n"
        " * disconnect is delivered cleanly on resume in rtw_resume_process_normal(). */\n"
        "static void rtw_suspend_normal(struct adapter *padapter)\n"
        "{\n"
        "\tstruct net_device *pnetdev = padapter->pnetdev;\n\n"
        "\tif (pnetdev)\n"
        "\t\trtw_netif_stop_queue(pnetdev);\n\n"
        "\tpadapter->mlmepriv.not_indic_disco = 1;\n"
        "\trtw_suspend_free_assoc_resource(padapter);"
    )
    assert sn37_old in s37c, "os_intfs.c rtw_suspend_normal needle not found"
    s37c = s37c.replace(sn37_old, sn37_new, 1)

    roam37_old = (
        "\tif (rtw_chk_roam_flags(padapter, RTW_ROAM_ON_RESUME)) {\n"
        "\t\tif (check_fwstate(pmlmepriv, WIFI_STATION_STATE)\n"
        "\t\t\t&& check_fwstate(pmlmepriv, _FW_LINKED)) {\n"
        "\t\t\trtw_set_to_roam(padapter, 1);\n"
        "\t\t}\n"
        "\t}"
    )
    roam37_new = (
        "\t/* TR10RS1_SUSPEND_DISCO: never set to_roam=1 on suspend, otherwise rtw_indicate_disconnect()\n"
        "\t * skips cfg80211_disconnected() and leaves wdev->connected stuck true (-EALREADY on resume). */\n"
        "\trtw_set_to_roam(padapter, 0);"
    )
    assert roam37_old in s37c, "os_intfs.c rtw_suspend_free_assoc_resource roam needle not found"
    s37c = s37c.replace(roam37_old, roam37_new, 1)

    res37_old = (
        "\tif (!padapter) {\n"
        "\t\tret = -1;\n"
        "\t\tgoto exit;\n"
        "\t}\n\n"
        "\tpnetdev = padapter->pnetdev;"
    )
    res37_new = (
        "\tif (!padapter) {\n"
        "\t\tret = -1;\n"
        "\t\tgoto exit;\n"
        "\t}\n"
        "\tpadapter->mlmepriv.not_indic_disco = 0;\n\n"
        "\tpnetdev = padapter->pnetdev;"
    )
    assert res37_old in s37c, "os_intfs.c rtw_resume_process_normal start needle not found"
    s37c = s37c.replace(res37_old, res37_new, 1)

    open(p37c, "w", encoding="utf-8", newline="\n").write(s37c)
    print("Patched drivers/staging/rtl8723bs/os_dep/os_intfs.c (TR10RS1_SILENT_SUSPEND + clean resume disconnect)")

p37e = "drivers/staging/rtl8723bs/os_dep/ioctl_cfg80211.c"
s37e = open(p37e, "r", encoding="utf-8").read()
if "pwdev->connected" not in s37e:
    dc37_old = (
        "\tif (!padapter->mlmepriv.not_indic_disco) {\n"
        "\t\tif (check_fwstate(&padapter->mlmepriv, _FW_LINKED)) {\n"
        "\t\t\tcfg80211_disconnected(padapter->pnetdev, 0,"
    )
    dc37_new = (
        "\tif (!padapter->mlmepriv.not_indic_disco) {\n"
        "\t\tif (check_fwstate(&padapter->mlmepriv, _FW_LINKED) || pwdev->connected) {\n"
        "\t\t\tcfg80211_disconnected(padapter->pnetdev, 0,"
    )
    assert dc37_old in s37e, "ioctl_cfg80211.c indicate_disconnect needle not found"
    s37e = s37e.replace(dc37_old, dc37_new, 1)

    open(p37e, "w", encoding="utf-8", newline="\n").write(s37e)
    print("Patched drivers/staging/rtl8723bs/os_dep/ioctl_cfg80211.c (pwdev->connected disconnect on resume)")

p37f = "drivers/staging/rtl8723bs/os_dep/mlme_linux.c"
s37f = open(p37f, "r", encoding="utf-8").read()
if "TR10RS1_WAKE_ALL_TXQ" not in s37f:
    wq37_old = "\tnetif_carrier_on(adapter->pnetdev);\n"
    wq37_new = (
        "\tnetif_carrier_on(adapter->pnetdev);\n"
        "\t/* TR10RS1_WAKE_ALL_TXQ: ensure all 4 WMM TX queues are awake so EAPOL 2/4 never drops */\n"
        "\trtw_netif_wake_queue(adapter->pnetdev);\n"
    )
    assert wq37_old in s37f, "mlme_linux.c rtw_os_indicate_connect needle not found"
    s37f = s37f.replace(wq37_old, wq37_new, 1)

    od37_old = (
        "\tnetif_carrier_off(adapter->pnetdev); /*  Do it first for tx broadcast pkt after disconnection issue! */\n\n"
        "\trtw_cfg80211_indicate_disconnect(adapter);"
    )
    od37_new = (
        "\t/* TR10RS1_SILENT_SUSPEND: suppress RTNETLINK carrier_off & nl80211 disconnect while suspending */\n"
        "\tif (!adapter->mlmepriv.not_indic_disco) {\n"
        "\t\tnetif_carrier_off(adapter->pnetdev);\n"
        "\t\trtw_cfg80211_indicate_disconnect(adapter);\n"
        "\t}"
    )
    assert od37_old in s37f, "mlme_linux.c rtw_os_indicate_disconnect needle not found"
    s37f = s37f.replace(od37_old, od37_new, 1)

    open(p37f, "w", encoding="utf-8", newline="\n").write(s37f)
    print("Patched drivers/staging/rtl8723bs/os_dep/mlme_linux.c (silent suspend + wake all 4 WMM TX queues on connect)")

# 39) Intel MEI/TXE S0i3 NETLINK abort fix (drivers/misc/mei/bus.c):
#     Keep mei_txe bound so 0000:00:1a.0 (SEC) enters D3 on suspend (required for true hardware S0i3
#     instead of stopping at S0i2), while suppressing mei::* child kobject_uevent broadcasts during
#     mei_stop()/dpm_suspend() so Android 8.1 healthd EPOLLWAKEUP NETLINK never aborts s2idle!
p39 = "drivers/misc/mei/bus.c"
s39 = open(p39, "r", encoding="utf-8").read()
if "TR10RS1_MEI_NO_UEVENT" not in s39:
    m39_old = "\tret = device_add(&cldev->dev);\n"
    m39_new = (
        "\t/* TR10RS1_MEI_NO_UEVENT: keep mei_txe bound for SEC D3/S0i3 without NETLINK uevent abort */\n"
        "\tdev_set_uevent_suppress(&cldev->dev, true);\n"
        "\tret = device_add(&cldev->dev);\n"
    )
    assert m39_old in s39, "mei/bus.c device_add needle not found"
    s39 = s39.replace(m39_old, m39_new, 1)
    open(p39, "w", encoding="utf-8", newline="\n").write(s39)
    print("Patched drivers/misc/mei/bus.c (TR10RS1_MEI_NO_UEVENT: true S0i3 without NETLINK abort)")

# 38) Intel Bay Trail efilinux reboot-to-droidboot/recovery fix (drivers/firmware/efi/efibc.c):
#     Upstream Linux efibc.c writes wdata[l] = L'\0' but passes len=l (without the UTF-16 NUL
#     terminator) to efi.set_variable(), causing TR10RS1 EFI/BOOT/bootx64.efi (efilinux) to fail
#     string comparison on LoaderEntryOneShot and fall back to normal Android boot ("main").
#     Include the UTF-16 NUL terminator (len + 1) so `adb reboot bootloader`/`fastboot`/`recovery` work!
p38 = "drivers/firmware/efi/efibc.c"
s38 = open(p38, "r", encoding="utf-8").read()
if "TR10RS1_EFIBC_NUL_TERM" not in s38:
    e38_old1 = (
        "\tret = efibc_set_variable(L\"LoaderEntryRebootReason\", reason,\n"
        "\t\t\t\t ucs2_strlen(reason));\n"
    )
    e38_new1 = (
        "\t/* TR10RS1_EFIBC_NUL_TERM: include trailing UTF-16 NUL required by Bay Trail efilinux */\n"
        "\tret = efibc_set_variable(L\"LoaderEntryRebootReason\", reason,\n"
        "\t\t\t\t ucs2_strlen(reason) + 1);\n"
    )
    e38_old2 = "\tefibc_set_variable(L\"LoaderEntryOneShot\", wdata, l);\n"
    e38_new2 = "\tefibc_set_variable(L\"LoaderEntryOneShot\", wdata, l + 1);\n"
    assert e38_old1 in s38, "efibc.c LoaderEntryRebootReason needle not found"
    assert e38_old2 in s38, "efibc.c LoaderEntryOneShot needle not found"
    s38 = s38.replace(e38_old1, e38_new1, 1).replace(e38_old2, e38_new2, 1)
    open(p38, "w", encoding="utf-8", newline="\n").write(s38)
    print("Patched drivers/firmware/efi/efibc.c (TR10RS1_EFIBC_NUL_TERM: UTF-16 NUL for droidboot/recovery)")
PY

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
