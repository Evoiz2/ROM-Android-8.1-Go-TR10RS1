# Android 8.1 Go (sin GApps) para Canaima / ECS TR10RS1

ROM ligera basada en **Android-x86 8.1-r6 (x86 32-bit)** + **Kernel Linux 4.19 LTS** optimizada para el procesador **Intel Atom Z3735F** y **1 GB de RAM** de la tablet **Canaima / ECS TR10RS1 (`TR10RS1_1`)**, compilable 100 % en la nube mediante **GitHub Actions** gratuitos.

> **ADVERTENCIA:** Proyecto exclusivo para la tablet **Canaima / ECS TR10RS1 (`baylake` / `TR10RS1_1`)**. **NO flashear en la TR10CS1** ni en otros modelos (riesgo de brick).

## Características principales
- **Android 8.1.0 Go Edition (`ro.config.low_ram=true`) sin GApps:** máximo ahorro de RAM y CPU en segundo plano.
- **ZRAM `lz4` de 512 MiB + LMKD Go:** compresión rápida en memoria (`vm.swappiness=100`, `vm.page-cluster=0`) para evitar cierres por falta de RAM.
- **UI y animaciones optimizadas:** overlay RRO nativo (`config_animateScreenLights=false`, sin fondos animados, sin Doze pesado), escalas de animación ágiles (`0.0` / `0.0` / `0.35`), cachés HWUI reducidas para 1 GB RAM y WebView en modo *single-process*.
- **Kernel 4.19 LTS (`maurossi/linux` `kernel-4.19.x_si`):**
  - Escalado dinámico GPU Intel ValleyView (`i915` RPS + RC6).
  - Inyección ACPI SSDT (`goodix_gt9271.aml`) para el táctil **`Goodix GT9271`** (`I2C4` `0x5d`, `GPO2` pin 3 / IRQ 389).
  - Soporte para audio `bytcr_rt5640`, Wi-Fi/BT `RTL8723BS`, sensores Bosch (`bmc150`) y PMIC `AXP288`.
- **Compatible con `droidboot`:** `boot.img` estándar (`ANDROID!`, page size 2048), tabla GPT `partition.tbl` (+2.15 GiB en `/data`) y `system.img` en **Android Sparse v1.0** sin chunks `FILL 0xCAC2`.

## Compilación gratis en GitHub Actions
1. Crea un repositorio **público** en GitHub y sube todo el contenido de esta carpeta.
2. Ve a la pestaña **Actions**:
   - Ejecuta **`Build Kernel 4.19 (TR10RS1)`** primero (`workflow_dispatch`) o deja que **`Build ROM Android 8.1 Go (TR10RS1)`** compile todo automáticamente.
3. Descarga el `.zip` generado en los **Artifacts** (o desde **Releases** si publicas un tag `v*`).

## Créditos y referencias
- Basado en los descubrimientos de hardware, tabla GPT y scripts `droidboot` de [PotatoCharge/ROM-Android-6.0-TR10RS1](https://github.com/PotatoCharge/ROM-Android-6.0-TR10RS1).
- Base del sistema: [Android-x86 8.1-r6](https://www.android-x86.org/) y kernel [`maurossi/linux`](https://github.com/maurossi/linux).
