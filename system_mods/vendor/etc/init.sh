# TR10RS1 Bay Trail hardware hooks for Android-x86 8.1 /system/etc/init.sh

function init_misc()
{
    setprop ro.product.manufacturer "ECS"
    setprop ro.product.model "TR10RS1"
    [ -d /sys/devices/system/cpu/cpu0/cpufreq ] || modprobe acpi-cpufreq
    mount | grep '/data ' | grep -qE 'tmpfs|9p'
    [ $? -eq 0 ] && set_prop_if_empty ro.sys.sdcardfs false
}

function init_hal_bluetooth()
{
    local r
    for r in /sys/class/rfkill/*; do
        [ -e "$r/type" ] || continue
        local t
        t=$(cat "$r/type" 2>/dev/null)
        [ "$t" = "wlan" -o "$t" = "bluetooth" ] && echo 1 > "$r/state"
    done

    if dmesg -t | grep -qE '8723bs.*BT|OBDA8723'; then
        local tty
        tty=$(dmesg -t | grep -E 'tty.*MMIO' | awk '{print $2}' | head -1)
        if [ -n "$tty" ] && [ -e "$tty" ]; then
            ln -sf "$tty" /dev/rtk_h5
            start rtk_hciattach
        fi
    fi
}

function post_init()
{
    setprop ro.product.manufacturer "ECS"
    setprop ro.product.model "TR10RS1"
    setprop app.setupwizard.disable 1
    set_property config.override_forced_orient true

    # Bind USB OTG UDC controller so ConfigFS/FunctionFS ADB works automatically
    local udc
    udc=$(ls /sys/class/udc 2>/dev/null | head -n1)
    [ -n "$udc" ] && setprop sys.usb.controller "$udc"

    # Load Wi-Fi, Audio, and Bluetooth kernel modules after /system/etc/firmware is available
    modprobe r8723bs 2>/dev/null || true
    modprobe snd-soc-sst-bytcr-rt5640 2>/dev/null || true
    modprobe hci_uart 2>/dev/null || true

    # Backlight permissions
    for b in /sys/class/backlight/*/brightness; do
        [ -e "$b" ] && chown 1000.1000 "$b" && chmod 0664 "$b"
    done
}

function post_bootcomplete()
{
    setprop app.setupwizard.disable 1
}
