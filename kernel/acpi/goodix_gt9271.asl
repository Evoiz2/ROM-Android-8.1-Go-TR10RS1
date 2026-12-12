/*
 * ACPI SSDT Overlay para el panel táctil Goodix GT9271 en Canaima TR10RS1
 *
 * Datos verificados desde hardware real (Android 6.0 / sysfs / proc):
 *   - Controlador I2C : \_SB_.I2C4 (80860F41:03, bus 4)
 *   - Dirección I2C   : 0x5d (4-005d, gtfwver=9271.1040.46)
 *   - Pin INT         : \_SB_.GPO2 pin 3 (IRQ 389 en 3.10, pad-31, flanco de bajada)
 *
 * En kernel 4.19 (drivers/input/touchscreen/goodix.c), el pin RST es opcional;
 * si no se declara gpiod_rst, el driver realiza probe en 0x5d, lee la config
 * residente del chip y registra el dispositivo usando GpioInt como client->irq.
 */
DefinitionBlock ("goodix_gt9271.aml", "SSDT", 1, "TR10RS", "GT9271", 0x00000001)
{
    External (\_SB_.I2C4, DeviceObj)
    External (\_SB_.GPO2, DeviceObj)

    Scope (\_SB_.I2C4)
    {
        Device (TPD0)
        {
            Name (_HID, "GDIX1001")
            Name (_CID, "GDIX1001")
            Name (_UID, 0x01)

            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }

            Name (RBUF, ResourceTemplate ()
            {
                I2cSerialBusV2 (0x005D, ControllerInitiated, 0x00061A80,
                    AddressingMode7Bit, "\\_SB_.I2C4",
                    0x00, ResourceConsumer, , Exclusive, )

                GpioInt (Edge, ActiveLow, ExclusiveAndWake, PullUp, 0x0000,
                    "\\_SB_.GPO2", 0x00, ResourceConsumer, , )
                    { 0x0003 }
            })

            Method (_CRS, 0, Serialized)
            {
                Return (RBUF)
            }
        }
    }
}
