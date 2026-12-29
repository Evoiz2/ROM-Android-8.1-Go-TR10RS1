# Android 8.1 Go para Canaima / ECS TR10RS1

ROM personalizada basada en **Android-x86 8.1-r6 (`x86` 32-bit, API 27)** con **Kernel Linux 6.6 LTS** compilado con **Clang + ThinLTO**, optimizada específicamente para el hardware **Intel Atom Z3735F** (Bay Trail, SSE4.2) y **1 GB de RAM** de la tablet **Canaima / ECS TR10RS1 (`baylake` / `TR10RS1_1`)**.

> **ADVERTENCIA:** Proyecto exclusivo para la tablet **Canaima / ECS TR10RS1 (`TR10RS1_1`)**. **No flashear en la TR10CS1** ni en otros modelos (riesgo de daño irreversible).

## Características principales

- **Sistema ligero Android 8.1.0 Go Edition (`ro.config.low_ram=true`):** sin GApps propietarios, con renderizador **OpenGLRenderer** nativo para máxima fluidez en GPU Intel HD Gen7 (Bay Trail).
- **Kernel Linux 6.6 LTS dedicado y reproducible:** compilado desde el fork propio pineado por commit SHA exacto ([`Evoiz2/kernel-tr10rs1-6.6`](https://github.com/Evoiz2/kernel-tr10rs1-6.6), rama `tr10rs1-6.6`, tag `tr10rs1-6.6-r1`), organizado en commits limpios por subsistema sobre `Darkmatter-kernel crimson`.
- **Soporte completo de hardware TR10RS1 verificado:**
  - **Suspensión profunda `S0i3` con Wi-Fi activo:** `mei_txe` en D3 sin abortos NETLINK (`TR10RS1_MEI_NO_UEVENT`) y `rtl8723bs` con suspensión silenciosa y reconexión limpia al despertar (`TR10RS1_SILENT_SUSPEND`).
  - **Pantalla eDP y retroiluminación LPSS PWM0:** apagado limpio a ciclo 0 % antes de deshabilitar PWM (`TR10RS1_PWM_LPSS_ZERO_OFF`), eliminando parpadeos blancos y pantallas negras iluminadas tras suspender.
  - **Táctil Goodix GT9271:** inyección ACPI SSDT (`goodix_gt9271.aml`) + configuración de pinmux/IRQ en `pinctrl-baytrail` (SUS GPIO 3).
  - **Cámaras duales AtomISP2400:** trasera **OV2680** (`/dev/video0`) y frontal **GC0310** (`/dev/video1`) con multi-open, ajuste de balance de blancos/saturación MACC en hardware y `hmm_bo` con reclaim verificado bajo estrés continuo.
  - **Audio `bytcr_rt5640`:** altavoz, detección de auriculares 3.5 mm (SUS GPIO 27) y micrófono DMIC1 con divisor de reloj de fábrica.
  - **Micro-USB Dual-Role:** modo dispositivo ADB/MTP (`DWC3`) y modo OTG Host (`xHCI` + `TUSB1210` + `extcon-axp288`).
  - **PMIC AXP288 y controles:** Fuel Gauge calibrado (`6456 mAh`, curva OCV `RS1_TCL_8100`, caché por `boottime` + refresco instantáneo del porcentaje al despertar de `S0i3`), cargador ajustado (`VHOLD=4.1V`), acelerómetro `BMA222E` y botón Power con debounce de 60 ms al soltar.
  - **Reinicio directo a Droidboot/Recovery:** corrección UTF-16 NUL en `efibc` (`adb reboot bootloader` / `recovery` funcionales desde el sistema).
- **Optimización para 1 GB de RAM:** ZRAM `lz4` de **640 MiB** (4 streams, `vm.swappiness=60`, MGLRU), cachés HWUI calibradas (`32/16/4`), frecuencia mínima de GPU `312 MHz`, montaje `/data` con `noatime,nodiratime,commit=60` y servicios de ubicación residentes de microG deshabilitados.
- **Aplicaciones FOSS y compatibilidad ARM:** **Intel Houdini 8** (`armeabi-v7a`), **microG 0.3.18** con *Signature Spoofing*, **Google Android System WebView 122** (`single-process`), **Rootless Launcher3 Go v3.9.1**, **Aurora Store**, **Via Browser** y **NewPipe 0.29.3**.
- **Empaquetado compatible con `droidboot`:** `boot.img` estándar (`ANDROID!`, page size 2048), tabla GPT `partition.tbl` y `system.img` en formato **Android Sparse v1.0**.

## Compilación en GitHub Actions

1. Ve a la pestaña **Actions** del repositorio.
2. Ejecuta manualmente **`Build ROM Android 8.1 Go (TR10RS1)`** (`workflow_dispatch`). Opcionalmente puedes pasar un `kernel_artifact_run_id` para reutilizar un kernel ya compilado.
3. Descarga `ROM-Android-8.1-Go-TR10RS1` desde **Artifacts** (o `tr10rs1-boot-img` para pruebas rápidas de kernel).

## Instalación

1. Extrae el archivo `ROM.ANDROID.8.1.GO.TR10RS1.zip`.
2. Inicia la tablet en modo **Droidboot** (`adb reboot bootloader` o `Volumen+` + `Power`).
3. Ejecuta el script de instalación (`flash_tr10rs1.bat` en Windows o `flash_tr10rs1.sh` en Linux). Usa el modo actualización (`--update`) si ya tienes esta ROM y deseas conservar tus datos.

## Repositorios relacionados y créditos

- **Kernel 6.6 LTS para TR10RS1:** [Evoiz2/kernel-tr10rs1-6.6](https://github.com/Evoiz2/kernel-tr10rs1-6.6)
- **Versión Android 11 Go:** [Evoiz2/ROM-Android-11-Go-TR10RS1](https://github.com/Evoiz2/ROM-Android-11-Go-TR10RS1)
- **Referencias base:** [Android-x86 8.1-r6](https://www.android-x86.org/), [Darkmatter-kernel](https://github.com/hmtheboy154/Darkmatter-kernel) y los aportes de particionado/Droidboot de [PotatoCharge/ROM-Android-6.0-TR10RS1](https://github.com/PotatoCharge/ROM-Android-6.0-TR10RS1).
