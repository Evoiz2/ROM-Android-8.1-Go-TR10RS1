# TR10RS1 Bay Trail hardware hooks for Android-x86 8.1 /system/etc/init.sh

function setup_tr10rs1_audio()
{
    local c cid
    for c in $(grep '\[.*\]' /proc/asound/cards 2>/dev/null | awk '{print $1}'); do
        cid=$(cat /proc/asound/card$c/id 2>/dev/null)
        if [ "$cid" = "bytcrrt5640" ]; then
            # 1) Intel Bay Trail SST DSP mixer (TR10RS1 hardware routing: SSP0/modem_out -> RT5640 AIF1)
            alsa_amixer -c $c cset name='media0_out mix 0 media0_in Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='media0_out mix 0 media1_in Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='media0_in Gain 0 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='media0_in Gain 0 Volume' 0,0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='media1_in Gain 0 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='media1_in Gain 0 Volume' 0,0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='pcm0_in Gain 0 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='pcm0_in Gain 0 Volume' 0,0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='modem_out mix 0 pcm0_in Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='modem_out Gain 0 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='modem_out Gain 0 Volume' 0,0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='modem_in Gain 0 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='modem_in Gain 0 Volume' 0,0 >/dev/null 2>&1

            # 2) Realtek RT5640 AIF1 (INF1 -> DAC1 -> Stereo DAC)
            alsa_amixer -c $c cset name='DAC MIXL INF1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='DAC MIXR INF1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Stereo DAC MIXL DAC L1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Stereo DAC MIXR DAC R1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='DAC1 Playback Volume' 175,175 >/dev/null 2>&1

            # 3) Stereo Speaker output
            alsa_amixer -c $c cset name='SPK MIXL DAC L1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='SPK MIXR DAC R1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='SPOL MIX SPKVOL L Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='SPOR MIX SPKVOL R Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Speaker Channel Switch' on,on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Speaker L Playback Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Speaker R Playback Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Speaker Playback Volume' 35,35 >/dev/null 2>&1
            alsa_amixer -c $c cset name='Speaker Switch' on >/dev/null 2>&1

            # 4) Headphone path prepared
            alsa_amixer -c $c cset name='OUT MIXL DAC L1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='OUT MIXR DAC R1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='HPO MIX HPVOL Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='HPO MIX DAC1 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='HP Playback Volume' 31,31 >/dev/null 2>&1

            # 5) Internal digital microphone (DMIC1 on IN1P -> SSP0 modem_in -> pcm1_out)
            alsa_amixer -c $c cset name='pcm1_out mix 0 modem_in Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='pcm1_out Gain 0 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='pcm1_out Gain 0 Volume' 0,0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='Stereo ADC2 Mux' 0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='Stereo ADC MIXL ADC1 Switch' off >/dev/null 2>&1
            alsa_amixer -c $c cset name='Stereo ADC MIXR ADC1 Switch' off >/dev/null 2>&1
            alsa_amixer -c $c cset name='Stereo ADC MIXL ADC2 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Stereo ADC MIXR ADC2 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC L2 Mux' 0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC R2 Mux' 0 >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC MIXL ADC1 Switch' off >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC MIXR ADC1 Switch' off >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC MIXL ADC2 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC MIXR ADC2 Switch' on >/dev/null 2>&1
            alsa_amixer -c $c cset name='ADC Capture Switch' on,on >/dev/null 2>&1
            alsa_amixer -c $c cset name='ADC Capture Volume' 90,90 >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC Capture Switch' on,on >/dev/null 2>&1
            alsa_amixer -c $c cset name='Mono ADC Capture Volume' 85,85 >/dev/null 2>&1
            alsa_amixer -c $c cset name='Internal Mic Switch' on >/dev/null 2>&1
        fi
    done
}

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
    # OBDA8723:00 (RTL8723BS BT) is probed natively by kernel hci_h5 serdev
    # using /lib/firmware/rtl_bt/rtl8723bs_fw.bin + rtl8723bs_config-OBDA8723.bin.
    # Do NOT launch rtk_hciattach on the same UART.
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

    # Load Wi-Fi, Audio (DMI auto-selects SSP0->AIF1 25MHz + SUS GPIO 27 jack), and Bluetooth modules
    modprobe r8723bs 2>/dev/null || true
    modprobe snd-soc-sst-bytcr-rt5640 2>/dev/null || true
    modprobe hci_uart 2>/dev/null || true

    setup_tr10rs1_audio

    # Backlight permissions
    for b in /sys/class/backlight/*/brightness; do
        [ -e "$b" ] && chown 1000.1000 "$b" && chmod 0664 "$b"
    done
}

function post_bootcomplete()
{
    setprop app.setupwizard.disable 1
    setup_tr10rs1_audio
}
