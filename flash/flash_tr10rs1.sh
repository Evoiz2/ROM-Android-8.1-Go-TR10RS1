#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Script de flasheo Fastboot (droidboot) para Canaima / ECS TR10RS1 (TR10RS1_1)
# Busca las imágenes directamente en la raíz de la carpeta del script (o $OUT):
#   partition.tbl, esp.img, fastboot.img, recovery.img, config.img, boot.img, system.img
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${OUT:-$SCRIPT_DIR}"
FASTBOOT="${FASTBOOT:-fastboot}"

# Valores publicados por droidboot de la TR10RS1 (verificados en el binario)
EXPECTED_PRODUCT="baylake"
EXPECTED_KERNEL="droidboot"

# Opciones por defecto (instalación completa + reparticionado)
REPART=true
WIPE_DATA=true
CHECK_DEVICE=true
REBOOT_AFTER=true
DRY_RUN=false
ASSUME_YES=false

usage() {
  cat <<EOF
Uso: $(basename "$0") [opciones]

Modos de operación:
  (sin opciones)   Instalación completa: reparticiona con partition.tbl,
                   formatea particiones ext4 y flashea esp.img, fastboot.img,
                   recovery.img, config.img, boot.img y system.img.
  --update         Actualización sin borrar datos: conserva GPT y /data; solo
                   flashea config.img, boot.img y system.img, y limpia cache.
  --no-repart      Instalación limpia sin cambiar la tabla GPT actual: flashea
                   recovery.img, config.img, boot.img y system.img, y formatea cache y data.

Opciones adicionales:
  --force          Omite la verificación de dispositivo (getvar product/kernel).
  --no-reboot      Deja la tablet en modo droidboot al terminar (sin continue).
  --dry-run        Valida los archivos y muestra los comandos sin ejecutarlos.
  -y, --yes        No pide confirmación interactiva antes de borrar datos.
  -h, --help       Muestra esta ayuda.

Archivos esperados en la raíz de la carpeta:
  partition.tbl, esp.img, fastboot.img, recovery.img, config.img, boot.img, system.img

Variables de entorno:
  OUT              Carpeta raíz con las imágenes (por defecto: carpeta del script).
  FASTBOOT         Ruta al binario fastboot (por defecto: 'fastboot' en PATH).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --update)
      REPART=false
      WIPE_DATA=false
      ;;
    --no-repart)
      REPART=false
      WIPE_DATA=true
      ;;
    --force)
      CHECK_DEVICE=false
      ;;
    --no-reboot)
      REBOOT_AFTER=false
      ;;
    --dry-run)
      DRY_RUN=true
      ;;
    -y|--yes)
      ASSUME_YES=true
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: opción desconocida '$1'." >&2
      echo "Usa --help para ver las opciones disponibles." >&2
      exit 1
      ;;
  esac
  shift
done

# Archivos fijos en la raíz de $OUT
PARTITION_TBL="$OUT/partition.tbl"
IMG_ESP="$OUT/esp.img"
IMG_FASTBOOT="$OUT/fastboot.img"
IMG_BOOT="$OUT/boot.img"
IMG_RECOVERY="$OUT/recovery.img"
IMG_CONFIG="$OUT/config.img"
IMG_SYSTEM="$OUT/system.img"

IN_CRITICAL_SECTION=false
on_error() {
  local rc=$?
  echo "" >&2
  echo "============================================================" >&2
  echo "ERROR: El proceso se detuvo (código de salida: $rc)." >&2
  if [ "$IN_CRITICAL_SECTION" = true ]; then
    echo "ATENCIÓN: El fallo ocurrió durante el reparticionado/flasheo." >&2
    echo "NO apagues ni reinicies la tablet todavía." >&2
    echo "Revisa el mensaje de error y vuelve a ejecutar el script" >&2
    echo "mientras la tablet siga en droidboot." >&2
  fi
  echo "============================================================" >&2
  exit "$rc"
}
trap on_error ERR

require_file() {
  local path="$1"
  if [ ! -s "$path" ]; then
    echo "Error: falta el archivo requerido o está vacío: $path" >&2
    exit 1
  fi
}

run_fb() {
  if [ "$DRY_RUN" = true ]; then
    printf '[dry-run] %q' "$FASTBOOT"
    for arg in "$@"; do
      if [[ "$arg" == "$OUT/"* ]]; then
        printf ' %q' "./${arg#"$OUT"/}"
      else
        printf ' %q' "$arg"
      fi
    done
    printf '\n'
  else
    echo "+ $FASTBOOT $*"
    "$FASTBOOT" "$@"
  fi
}

get_fb_var() {
  local var="$1"
  local out
  out="$("$FASTBOOT" getvar "$var" 2>&1 || true)"
  printf '%s\n' "$out" | awk -F': ' -v k="$var" '$1 == k { gsub(/\r/, "", $2); print $2; exit }'
}

echo ""
echo "**************************************************"
echo "*** Flash Fastboot - Canaima / ECS TR10RS1     ***"
echo "*** Android-x86 8.1 Go (Intel Bay Trail)        ***"
echo "**************************************************"
echo ""

# 1. Verificar herramienta fastboot
if ! command -v "$FASTBOOT" >/dev/null 2>&1; then
  echo "Error: no se encontró '$FASTBOOT' en PATH." >&2
  exit 1
fi

# 2. Verificar todos los archivos requeridos ANTES de tocar la tablet
require_file "$IMG_CONFIG"
require_file "$IMG_BOOT"
require_file "$IMG_SYSTEM"
if [ "$REPART" = true ]; then
  require_file "$PARTITION_TBL"
  require_file "$IMG_ESP"
  require_file "$IMG_FASTBOOT"
  require_file "$IMG_RECOVERY"
elif [ "$WIPE_DATA" = true ]; then
  require_file "$IMG_RECOVERY"
fi

# Mostrar resumen
echo "Carpeta raíz           : $OUT"
if [ "$REPART" = true ]; then
  echo "Modo                   : Instalación completa + reparticionado"
  echo "Archivos               : partition.tbl, esp.img, fastboot.img, recovery.img, config.img, boot.img, system.img"
elif [ "$WIPE_DATA" = true ]; then
  echo "Modo                   : Instalación limpia (sin cambiar GPT)"
  echo "Archivos               : recovery.img, config.img, boot.img, system.img"
else
  echo "Modo                   : Actualización (--update, conserva /data)"
  echo "Archivos               : config.img, boot.img, system.img"
fi
echo "Reiniciar al terminar  : $REBOOT_AFTER"
echo ""

if [ "$REPART" = true ] || [ "$WIPE_DATA" = true ]; then
  echo "ADVERTENCIA: Esta operación BORRARÁ todos los datos de usuario (/data)."
  if [ "$REPART" = true ]; then
    echo "             Además reescribirá la tabla de particiones GPT (p1..p16)."
    echo "             Asegúrate de tener batería suficiente y un cable USB estable."
  fi
  echo ""
  if [ "$DRY_RUN" = false ] && [ "$ASSUME_YES" = false ]; then
    read -r -p "¿Deseas continuar? Escribe 'SI' para confirmar: " CONFIRM
    if [ "$CONFIRM" != "SI" ]; then
      echo "Operación cancelada por el usuario."
      exit 0
    fi
    echo ""
  fi
fi

echo "Asegúrate de que la tablet esté en modo droidboot (Fastboot):"
echo "  1) Apaga la tablet completamente."
echo "  2) Mantén presionado [Power] + [Vol+] hasta entrar en droidboot"
echo "     (o ejecuta 'adb reboot bootloader' desde Android)."
echo "  3) Conéctala al PC por cable USB."
echo ""

# 3. Comprobar conexión y modelo del dispositivo
if [ "$DRY_RUN" = false ]; then
  echo "Verificando dispositivo en modo fastboot..."
  DEVICES_OUT="$("$FASTBOOT" devices 2>&1 || true)"
  if [ -z "$(printf '%s\n' "$DEVICES_OUT" | awk 'NF >= 2 { print $1; exit }')" ]; then
    echo "Error: no se detectó ninguna tablet en modo fastboot." >&2
    echo "Verifica la conexión USB y los permisos (o ejecuta con sudo si hace falta)." >&2
    exit 1
  fi
  echo "Dispositivo detectado:"
  printf '%s\n' "$DEVICES_OUT"
  echo ""

  if [ "$CHECK_DEVICE" = true ]; then
    DEV_PRODUCT="$(get_fb_var product)"
    DEV_KERNEL="$(get_fb_var kernel)"
    echo "getvar product : ${DEV_PRODUCT:-<vacío>}"
    echo "getvar kernel  : ${DEV_KERNEL:-<vacío>}"

    if [ "$DEV_PRODUCT" != "$EXPECTED_PRODUCT" ] || [ "$DEV_KERNEL" != "$EXPECTED_KERNEL" ]; then
      echo "" >&2
      echo "Error: dispositivo incompatible." >&2
      echo "Se esperaba product='$EXPECTED_PRODUCT' y kernel='$EXPECTED_KERNEL'." >&2
      echo "Si estás completamente seguro, usa --force para omitir esta comprobación." >&2
      exit 1
    fi
    echo "Dispositivo verificado correctamente (TR10RS1 / $DEV_PRODUCT)."
    echo ""
  fi
else
  echo "[dry-run] Omitiendo detección USB y verificación getvar."
  echo ""
fi

# 4. Fase de reparticionado y formateo (solo si REPART=true)
# Nota: droidboot de la TR10RS1 no publica 'partition-type', por lo que
# 'fastboot format' falla en fastboot moderno. En cambio, 'fastboot erase <part>'
# invoca internamente format_volume() -> make_ext4fs dentro de droidboot.
if [ "$REPART" = true ]; then
  IN_CRITICAL_SECTION=true
  echo "**************************************************"
  echo "*** Etapa 1: Reparticionando eMMC (GPT)        ***"
  echo "**************************************************"
  echo ""

  run_fb oem start_partitioning
  run_fb flash /tmp/partition.tbl "$PARTITION_TBL"
  run_fb oem partition /tmp/partition.tbl

  # Dar margen a ueventd para regenerar /dev/block/mmcblk0p* y by-label/*
  if [ "$DRY_RUN" = true ]; then
    echo "[dry-run] sleep 2"
  else
    sleep 2
  fi

  # Formatear particiones ext4 con sus nuevos tamaños usando make_ext4fs de droidboot
  # (No se usa 'oem wipe reserved' porque nuke_volume en droidboot tiene un bug de
  # read-back memcmp(4MB) en particiones < 4 MB; además reserved ya está vacía.)
  run_fb erase factory
  run_fb erase config
  run_fb erase cache
  run_fb erase logs
  run_fb erase data
  run_fb oem stop_partitioning
  echo ""
fi

# 5. Fase de flasheo de particiones
echo "**************************************************"
echo "*** Etapa 2: Flasheando imágenes               ***"
echo "**************************************************"
echo ""

if [ "$REPART" = true ]; then
  # ESP se mantiene en los mismos sectores (40..131111) y esp.img es raw completa (64 MiB)
  run_fb flash ESP "$IMG_ESP"
  run_fb flash fastboot "$IMG_FASTBOOT"
  run_fb flash recovery "$IMG_RECOVERY"
  run_fb flash config "$IMG_CONFIG"
elif [ "$WIPE_DATA" = true ]; then
  run_fb flash recovery "$IMG_RECOVERY"
  run_fb erase config
  run_fb flash config "$IMG_CONFIG"
  run_fb erase cache
  run_fb erase data
else
  # Modo --update: conserva /data, factory y logs; restaura /config (calibración de batería)
  run_fb erase cache
  run_fb flash config "$IMG_CONFIG"
fi

run_fb flash boot "$IMG_BOOT"
run_fb erase system
run_fb -S 128M flash system "$IMG_SYSTEM"

IN_CRITICAL_SECTION=false
echo ""

# 6. Reinicio final
if [ "$REBOOT_AFTER" = true ]; then
  echo "Reiniciando la tablet hacia Android..."
  run_fb continue
else
  echo "Opción --no-reboot activa: la tablet permanece en droidboot."
fi

echo ""
echo "**************************************************"
echo "*** Proceso finalizado correctamente.          ***"
echo "**************************************************"
echo ""
