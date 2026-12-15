/*
 * ACPI SSDT para habilitar pantalla tactil Goodix GT9271 en Canaima TR10RS1
 * (Intel Bay Trail Z3735F) bajo Linux y Android-x86 / BlissOS.
 *
 * Datos verificados directamente en hardware y kernel de fabrica:
 *   - Controlador: Goodix GT9271 (1280x800, trigger edge falling)
 *   - Bus I2C    : \_SB.I2C4 (ACPI 80860F41 _UID=4 / PCI 80860F44 / Linux i2c-4)
 *   - Dir. I2C   : 0x5D (7-bit), 400 kHz
 *   - IRQ (INT)  : \_SB.GPO2 (INT33FC:02), pin 3 (GPIO 133 en kernel 3.10)
 *   - Reset (RST): \_SB.GPO1 (INT33FC:01), pin 26 / 0x1A (GPIO 128 en kernel 3.10)
 */

DefinitionBlock ("", "SSDT", 2, "CUSTOM", "TR10GTCH", 0x00000001)
{
    External (\_SB.I2C4, DeviceObj)

    Scope (\_SB.I2C4)
    {
        Device (GTCH)
        {
            Name (_HID, "GDIX1001")
            Name (_CID, "GDIX1001")
            Name (_DDN, "Goodix GT9271 Touch Controller")
            Name (_UID, One)

            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }

            Method (_CRS, 0, NotSerialized)
            {
                Name (RBUF, ResourceTemplate ()
                {
                    I2cSerialBus (0x005D, ControllerInitiated, 0x00061A80,
                        AddressingMode7Bit, "\_SB.I2C4",
                        0x00, ResourceConsumer, ,
                        )
                    /*
                     * ActiveHigh evita que kernel 4.9 gpiolib-acpi marque INT con
                     * GPIO_ACTIVE_LOW (lo que invertia INT durante el reset y
                     * seleccionaba 0x14 en lugar de 0x5D). goodix.ko usa igual
                     * IRQF_TRIGGER_FALLING leido del chip (TRIGGER: 0x01).
                     */
                    GpioInt (Edge, ActiveHigh, Exclusive, PullDefault, 0x0000,
                        "\_SB.GPO2", 0x00, ResourceConsumer, ,
                        )
                        {
                            0x0003
                        }
                    GpioIo (Exclusive, PullDefault, 0x0000, 0x0000, IoRestrictionNone,
                        "\_SB.GPO1", 0x00, ResourceConsumer, ,
                        )
                        {
                            0x001A
                        }
                })
                Return (RBUF)
            }

            Name (_DSD, Package (0x02)
            {
                ToUUID ("daffd814-6eba-4d8c-8a91-bc9bbf4aa301"),
                Package (0x02)
                {
                    Package (0x02)
                    {
                        "irq-gpios",
                        Package (0x04)
                        {
                            \_SB.I2C4.GTCH,
                            Zero,
                            Zero,
                            Zero
                        }
                    },
                    Package (0x02)
                    {
                        "reset-gpios",
                        Package (0x04)
                        {
                            \_SB.I2C4.GTCH,
                            One,
                            Zero,
                            Zero
                        }
                    }
                    /*
                     * Si en tu kernel/distro los ejes salen invertidos o rotados,
                     * puedes recompilar con iasl agregando aqui propiedades como:
                     * , Package (0x02) { "touchscreen-inverted-x", One }
                     * , Package (0x02) { "touchscreen-inverted-y", One }
                     * , Package (0x02) { "touchscreen-swapped-x-y", One }
                     */
                }
            })
        }
    }
}
