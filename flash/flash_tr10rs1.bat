@echo off
rem ===========================================================================
rem  Flasheo Fastboot (droidboot) para Canaima / ECS TR10RS1 (TR10RS1_1)
rem  Version Windows (CMD) de flash_tr10rs1.sh
rem
rem  Busca las imagenes en la carpeta de este archivo (o en la variable OUT):
rem    partition.tbl, esp.img, fastboot.img, recovery.img, config.img, boot.img, system.img
rem
rem  Nota: el texto es ASCII puro a proposito, para que se vea bien en
rem  cualquier pagina de codigos de la consola de Windows (CP850 / CP1252).
rem ===========================================================================

setlocal EnableExtensions DisableDelayedExpansion
title Flash Fastboot - Canaima / ECS TR10RS1

rem --- Detectar doble clic para dejar la ventana abierta al terminar ---------
set "PAUSE_AT_END="
echo %cmdcmdline% | find /i "%~nx0" >nul 2>&1 && set "PAUSE_AT_END=1"

rem --- Carpeta del script, sin barra final -----------------------------------
set "SCRIPT_DIR=%~dp0"
if "%SCRIPT_DIR:~-1%"=="\" set "SCRIPT_DIR=%SCRIPT_DIR:~0,-1%"

rem --- Carpeta raiz de las imagenes ------------------------------------------
if not defined OUT set "OUT=%SCRIPT_DIR%"
if "%OUT:~-1%"=="\" set "OUT=%OUT:~0,-1%"

rem --- Binario fastboot ------------------------------------------------------
rem Prioridad: variable FASTBOOT > fastboot.exe junto al script > PATH
if not defined FASTBOOT (
  if exist "%SCRIPT_DIR%\fastboot.exe" (
    set "FASTBOOT=%SCRIPT_DIR%\fastboot.exe"
  ) else (
    set "FASTBOOT=fastboot"
  )
)

rem --- Valores publicados por droidboot de la TR10RS1 ------------------------
set "EXPECTED_PRODUCT=baylake"
set "EXPECTED_KERNEL=droidboot"

rem --- Opciones por defecto: instalacion completa + reparticionado -----------
set "REPART=true"
set "WIPE_DATA=true"
set "CHECK_DEVICE=true"
set "REBOOT_AFTER=true"
set "DRY_RUN=false"
set "ASSUME_YES=false"
set "IN_CRITICAL=0"

rem --- Archivos fijos en la raiz de OUT --------------------------------------
set "PARTITION_TBL=%OUT%\partition.tbl"
set "IMG_ESP=%OUT%\esp.img"
set "IMG_FASTBOOT=%OUT%\fastboot.img"
set "IMG_BOOT=%OUT%\boot.img"
set "IMG_RECOVERY=%OUT%\recovery.img"
set "IMG_CONFIG=%OUT%\config.img"
set "IMG_SYSTEM=%OUT%\system.img"

rem --- Archivo temporal para capturar la salida de fastboot ------------------
if defined TEMP (
  set "TMPOUT=%TEMP%\tr10rs1_fastboot_%RANDOM%.tmp"
) else (
  set "TMPOUT=%SCRIPT_DIR%\tr10rs1_fastboot_%RANDOM%.tmp"
)

rem ===========================================================================
rem  Argumentos
rem ===========================================================================
:parse_args
if "%~1"=="" goto :args_done
if /i "%~1"=="--update" goto :arg_update
if /i "%~1"=="--no-repart" goto :arg_no_repart
if /i "%~1"=="--force" goto :arg_force
if /i "%~1"=="--no-reboot" goto :arg_no_reboot
if /i "%~1"=="--dry-run" goto :arg_dry_run
if /i "%~1"=="-y" goto :arg_yes
if /i "%~1"=="--yes" goto :arg_yes
if /i "%~1"=="-h" goto :arg_help
if /i "%~1"=="--help" goto :arg_help
if /i "%~1"=="/?" goto :arg_help
echo Error: opcion desconocida '%~1'.>&2
echo Usa --help para ver las opciones disponibles.>&2
call :cleanup
if defined PAUSE_AT_END pause
exit /b 1

:arg_update
set "REPART=false"
set "WIPE_DATA=false"
shift
goto :parse_args

:arg_no_repart
set "REPART=false"
set "WIPE_DATA=true"
shift
goto :parse_args

:arg_force
set "CHECK_DEVICE=false"
shift
goto :parse_args

:arg_no_reboot
set "REBOOT_AFTER=false"
shift
goto :parse_args

:arg_dry_run
set "DRY_RUN=true"
shift
goto :parse_args

:arg_yes
set "ASSUME_YES=true"
shift
goto :parse_args

:arg_help
call :usage
call :cleanup
if defined PAUSE_AT_END pause
exit /b 0

:args_done

rem ===========================================================================
rem  Inicio
rem ===========================================================================
echo.
echo **************************************************
echo *** Flash Fastboot - Canaima / ECS TR10RS1     ***
echo *** Android-x86 8.1 Go - Intel Bay Trail        ***
echo **************************************************
echo.

rem --- 1. Verificar herramienta fastboot -------------------------------------
if exist "%FASTBOOT%" goto :fastboot_ok
where "%FASTBOOT%" >nul 2>&1
if errorlevel 1 goto :no_fastboot
:fastboot_ok

rem --- 2. Verificar todos los archivos requeridos ANTES de tocar la tablet ---
call :require_file "%IMG_CONFIG%"
if errorlevel 1 goto :fail
call :require_file "%IMG_BOOT%"
if errorlevel 1 goto :fail
call :require_file "%IMG_SYSTEM%"
if errorlevel 1 goto :fail
if /i not "%REPART%"=="true" goto :req_no_repart
call :require_file "%PARTITION_TBL%"
if errorlevel 1 goto :fail
call :require_file "%IMG_ESP%"
if errorlevel 1 goto :fail
call :require_file "%IMG_FASTBOOT%"
if errorlevel 1 goto :fail
call :require_file "%IMG_RECOVERY%"
if errorlevel 1 goto :fail
goto :req_done
:req_no_repart
if /i not "%WIPE_DATA%"=="true" goto :req_done
call :require_file "%IMG_RECOVERY%"
if errorlevel 1 goto :fail
:req_done

rem --- Resumen ---------------------------------------------------------------
echo Carpeta raiz           : %OUT%
echo Fastboot              : %FASTBOOT%
if /i "%REPART%"=="true" goto :sum_repart
if /i "%WIPE_DATA%"=="true" goto :sum_clean
echo Modo                   : Actualizacion --update, conserva /data
echo Archivos               : config.img, boot.img, system.img
goto :sum_reboot
:sum_repart
echo Modo                   : Instalacion completa + reparticionado
echo Archivos               : partition.tbl, esp.img, fastboot.img, recovery.img, config.img, boot.img, system.img
goto :sum_reboot
:sum_clean
echo Modo                   : Instalacion limpia sin cambiar GPT
echo Archivos               : recovery.img, config.img, boot.img, system.img
:sum_reboot
echo Reiniciar al terminar  : %REBOOT_AFTER%
echo.

rem --- Advertencia y confirmacion --------------------------------------------
if /i not "%REPART%"=="true" goto :warn_check_wipe
goto :warn
:warn_check_wipe
if /i not "%WIPE_DATA%"=="true" goto :after_warn
:warn
echo ADVERTENCIA: Esta operacion BORRARA todos los datos de usuario /data.
if /i not "%REPART%"=="true" goto :warn_end
echo              Ademas reescribira la tabla de particiones GPT p1..p16.
echo              Asegurate de tener bateria suficiente y un cable USB estable.
:warn_end
echo.
if /i "%DRY_RUN%"=="true" goto :after_warn
if /i "%ASSUME_YES%"=="true" goto :after_warn
set "CONFIRM="
set /p "CONFIRM=Deseas continuar? Escribe SI para confirmar: "
if /i "%CONFIRM%"=="SI" goto :confirmed
echo Operacion cancelada por el usuario.
goto :exit_ok
:confirmed
echo.
:after_warn

echo Asegurate de que la tablet este en modo droidboot (Fastboot):
echo   1) Apaga la tablet completamente.
echo   2) Manten presionado [Power] + [Vol+] hasta entrar en droidboot
echo      o ejecuta 'adb reboot bootloader' desde Android.
echo   3) Conectala al PC por cable USB.
echo.

rem --- 3. Comprobar conexion y modelo del dispositivo ------------------------
if /i "%DRY_RUN%"=="true" goto :device_dry
echo Verificando dispositivo en modo fastboot...
call "%FASTBOOT%" devices > "%TMPOUT%" 2>&1
set "DEVS="
for /f "usebackq tokens=1,*" %%A in ("%TMPOUT%") do if not defined DEVS set "DEVS=%%A"
if defined DEVS goto :device_present
echo Error: no se detecto ninguna tablet en modo fastboot.>&2
echo Verifica la conexion USB y el driver de Intel/Google.>&2
call :cleanup
if defined PAUSE_AT_END pause
exit /b 1
:device_present
echo Dispositivo detectado:
type "%TMPOUT%"
echo.
if /i not "%CHECK_DEVICE%"=="true" goto :device_done
call :get_fb_var product DEV_PRODUCT
call :get_fb_var kernel DEV_KERNEL
if defined DEV_PRODUCT goto :dev_p_ok
set "DEV_PRODUCT=(vacio)"
:dev_p_ok
if defined DEV_KERNEL goto :dev_k_ok
set "DEV_KERNEL=(vacio)"
:dev_k_ok
echo getvar product : %DEV_PRODUCT%
echo getvar kernel  : %DEV_KERNEL%
if /i not "%DEV_PRODUCT%"=="%EXPECTED_PRODUCT%" goto :bad_device
if /i not "%DEV_KERNEL%"=="%EXPECTED_KERNEL%" goto :bad_device
echo Dispositivo verificado correctamente: TR10RS1 / %DEV_PRODUCT%.
echo.
goto :device_done
:bad_device
echo.
echo Error: dispositivo incompatible.>&2
echo Se esperaba product='%EXPECTED_PRODUCT%' y kernel='%EXPECTED_KERNEL%'.>&2
echo Si estas completamente seguro, usa --force para omitir esta comprobacion.>&2
call :cleanup
if defined PAUSE_AT_END pause
exit /b 1
:device_done
goto :after_device
:device_dry
echo [dry-run] Omitiendo deteccion USB y verificacion getvar.
echo.
:after_device

rem ===========================================================================
rem  4. Fase de reparticionado y formateo (solo si REPART=true)
rem  Nota: droidboot de la TR10RS1 no publica 'partition-type', por lo que
rem  'fastboot format' falla en fastboot moderno. En cambio, 'fastboot erase'
rem  invoca internamente format_volume() -> make_ext4fs dentro de droidboot.
rem ===========================================================================
if /i not "%REPART%"=="true" goto :after_repart
set "IN_CRITICAL=1"
echo **************************************************
echo *** Etapa 1: Reparticionando eMMC (GPT)        ***
echo **************************************************
echo.

call :run_fb oem start_partitioning
if errorlevel 1 goto :fail
call :run_fb flash /tmp/partition.tbl "%PARTITION_TBL%"
if errorlevel 1 goto :fail
call :run_fb oem partition /tmp/partition.tbl
if errorlevel 1 goto :fail

rem Dar margen a ueventd para regenerar /dev/block/mmcblk0p* y by-label/*
if /i "%DRY_RUN%"=="true" goto :repart_sleep_dry
echo Esperando 2 segundos para que droidboot regenere las particiones...
ping -n 3 127.0.0.1 >nul 2>&1
goto :repart_sleep_done
:repart_sleep_dry
echo [dry-run] sleep 2
:repart_sleep_done

rem Formatear particiones ext4 con sus nuevos tamanos usando make_ext4fs
rem de droidboot. No se usa 'oem wipe reserved' por el bug de nuke_volume
rem con particiones menores a 4 MB.
call :run_fb erase factory
if errorlevel 1 goto :fail
call :run_fb erase config
if errorlevel 1 goto :fail
call :run_fb erase cache
if errorlevel 1 goto :fail
call :run_fb erase logs
if errorlevel 1 goto :fail
call :run_fb erase data
if errorlevel 1 goto :fail
call :run_fb oem stop_partitioning
if errorlevel 1 goto :fail
echo.
:after_repart

rem ===========================================================================
rem  5. Fase de flasheo de particiones
rem ===========================================================================
echo **************************************************
echo *** Etapa 2: Flasheando imagenes               ***
echo **************************************************
echo.

if /i not "%REPART%"=="true" goto :flash_no_repart
rem ESP se mantiene en los mismos sectores 40..131111 y esp.img es raw (64 MiB)
call :run_fb flash ESP "%IMG_ESP%"
if errorlevel 1 goto :fail
call :run_fb flash fastboot "%IMG_FASTBOOT%"
if errorlevel 1 goto :fail
call :run_fb flash recovery "%IMG_RECOVERY%"
if errorlevel 1 goto :fail
call :run_fb flash config "%IMG_CONFIG%"
if errorlevel 1 goto :fail
goto :flash_boot
:flash_no_repart
if /i not "%WIPE_DATA%"=="true" goto :flash_update
call :run_fb flash recovery "%IMG_RECOVERY%"
if errorlevel 1 goto :fail
call :run_fb erase config
if errorlevel 1 goto :fail
call :run_fb flash config "%IMG_CONFIG%"
if errorlevel 1 goto :fail
call :run_fb erase cache
if errorlevel 1 goto :fail
call :run_fb erase data
if errorlevel 1 goto :fail
goto :flash_boot
:flash_update
rem Modo --update: conserva /data, factory y logs; restaura /config (calibracion de bateria)
call :run_fb erase cache
if errorlevel 1 goto :fail
call :run_fb flash config "%IMG_CONFIG%"
if errorlevel 1 goto :fail
:flash_boot

call :run_fb flash boot "%IMG_BOOT%"
if errorlevel 1 goto :fail
call :run_fb erase system
if errorlevel 1 goto :fail
call :run_fb -S 128M flash system "%IMG_SYSTEM%"
if errorlevel 1 goto :fail

set "IN_CRITICAL=0"
echo.

rem --- 6. Reinicio final -----------------------------------------------------
if /i not "%REBOOT_AFTER%"=="true" goto :no_reboot
echo Reiniciando la tablet hacia Android...
call :run_fb continue
if errorlevel 1 goto :fail
goto :success
:no_reboot
echo Opcion --no-reboot activa: la tablet permanece en droidboot.

:success
echo.
echo **************************************************
echo *** Proceso finalizado correctamente.          ***
echo **************************************************
echo.
call :cleanup
if defined PAUSE_AT_END pause
exit /b 0

rem ===========================================================================
rem  Salidas de error
rem ===========================================================================
:no_fastboot
echo Error: no se encontro '%FASTBOOT%'.>&2
echo Instala Android platform-tools y agrega fastboot.exe al PATH,
echo o coloca fastboot.exe junto a este script.>&2
call :cleanup
if defined PAUSE_AT_END pause
exit /b 1

:fail
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" goto :fail_rc
set "RC=1"
:fail_rc
echo.
echo ============================================================
echo ERROR: El proceso se detuvo. Codigo de salida: %RC%
if not "%IN_CRITICAL%"=="1" goto :fail_no_warn
echo ATENCION: El fallo ocurrio durante el reparticionado/flasheo.
echo NO apagues ni reinicies la tablet todavia.
echo Revisa el mensaje de error y vuelve a ejecutar el script
echo mientras la tablet siga en droidboot.
:fail_no_warn
echo ============================================================
call :cleanup
if defined PAUSE_AT_END pause
exit /b %RC%

:exit_ok
call :cleanup
if defined PAUSE_AT_END pause
exit /b 0

rem ===========================================================================
rem  Subrutinas
rem ===========================================================================

rem --- Ejecuta fastboot (o solo muestra el comando en --dry-run) -------------
:run_fb
if /i "%DRY_RUN%"=="true" (
  echo [dry-run] %FASTBOOT% %*
  exit /b 0
)
echo + %FASTBOOT% %*
call "%FASTBOOT%" %*
if errorlevel 1 exit /b 1
exit /b 0

rem --- Comprueba que exista un archivo y que no este vacio -------------------
:require_file
if not exist "%~1" goto :rf_missing
for %%F in ("%~1") do if %%~zF EQU 0 goto :rf_empty
exit /b 0
:rf_missing
echo Error: falta el archivo requerido: %~1>&2
exit /b 1
:rf_empty
echo Error: el archivo esta vacio: %~1>&2
exit /b 1

rem --- Lee una variable getvar de droidboot ----------------------------------
rem %1 = variable a consultar (product, kernel...), %2 = variable de salida
:get_fb_var
set "_key=%~1"
set "_val="
set "_found="
call "%FASTBOOT%" getvar %_key% > "%TMPOUT%" 2>&1
for /f "usebackq tokens=1,* delims=:" %%A in ("%TMPOUT%") do call :parse_getvar "%%A" "%%B" "%_key%"
set "%~2=%_val%"
set "_key="
set "_val="
set "_found="
exit /b 0

rem %1 = clave de la linea, %2 = valor, %3 = clave buscada
:parse_getvar
if defined _found exit /b 0
set "_k=%~1"
if not "%_k:~0,13%"=="(bootloader) " goto :pgv_key
set "_k=%_k:~13%"
:pgv_key
if /i not "%_k%"=="%~3" exit /b 0
set "_found=1"
set "_val="
for /f "tokens=*" %%C in ("%~2") do set "_val=%%C"
call :trim_val
exit /b 0

rem --- Quita espacios finales del valor leido ---------------------------------
:trim_val
if not defined _val exit /b 0
if not "%_val:~-1%"==" " exit /b 0
set "_val=%_val:~0,-1%"
goto :trim_val

rem --- Borra el archivo temporal ---------------------------------------------
:cleanup
if defined TMPOUT del "%TMPOUT%" >nul 2>&1
exit /b 0

rem --- Ayuda ----------------------------------------------------------------
:usage
echo Uso: %~nx0 [opciones]
echo.
echo Modos de operacion:
echo   sin opciones     Instalacion completa: reparticiona con partition.tbl,
echo                    formatea particiones ext4 y flashea esp.img, fastboot.img,
echo                    recovery.img, config.img, boot.img y system.img.
echo   --update         Actualizacion sin borrar datos: conserva GPT y /data;
echo                    solo flashea config.img, boot.img y system.img, y limpia cache.
echo   --no-repart      Instalacion limpia sin cambiar la tabla GPT actual:
echo                    flashea recovery.img, config.img, boot.img y system.img, y
echo                    formatea cache y data.
echo.
echo Opciones adicionales:
echo   --force          Omite la verificacion de dispositivo getvar product/kernel.
echo   --no-reboot      Deja la tablet en modo droidboot al terminar.
echo   --dry-run        Valida los archivos y muestra los comandos sin ejecutarlos.
echo   -y, --yes        No pide confirmacion interactiva antes de borrar datos.
echo   -h, --help       Muestra esta ayuda.
echo.
echo Archivos esperados en la carpeta:
echo   partition.tbl, esp.img, fastboot.img, recovery.img, config.img, boot.img, system.img
echo.
echo Variables de entorno:
echo   OUT              Carpeta raiz con las imagenes. Por defecto: la del script.
echo   FASTBOOT         Ruta a fastboot.exe. Por defecto: fastboot.exe junto al
echo                    script o 'fastboot' del PATH.
echo.
echo Requisitos en Windows:
echo   - fastboot.exe de Android platform-tools.
echo   - Driver USB de Intel/Google instalado.
echo   - Tablet en modo droidboot y cable USB estable.
exit /b 0
