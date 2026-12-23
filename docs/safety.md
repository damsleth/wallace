# Safety

These files are for the 14-inch MacBook Pro with M4 Pro, Mac16,8 (System Report, Model Identifier). On any other Mac the addresses in the device
trees are wrong. First back up macOS to a disk that you then unplug.

## What can damage the Mac for good

- **Speakers.** Without software that watches how hot they get, ordinary music can destroy them. The image plays them only while its protection,
  `speakerguardd`, runs. The kernel in the releases keeps their amplifiers off and has no volume limit: do not
  turn them on in its device tree.
- **Voltages.** One wrong write to the power chips can kill the machine, and no reset repairs it. Never write to them by hand, and never turn on
  a driver that does without knowing exactly what it writes.
- **Firmware.** Never flash firmware from Linux. Never write to the Secure Enclave by hand: it holds the keys to your macOS disk.

## The kernel in the releases

The default device tree has no temperature limits. With all 14 cores busy, our Mac reached 100 °C while the fans reported 0 rpm: do
not run long, heavy loads. `t6040-j614s-wallace-daily-thermal.dts` adds limits, but has not been tried on hardware.

The kernel in the releases does not use the USB-C ports: charge with MagSafe.

## Your files

- macOS is on the same SSD. Never change the partition table from Linux, and never mount a macOS volume for writing.
- What a sudden loss of power does to files that Linux has just written is untested.

## If it goes wrong

Hold the power button until the Mac turns off. Then hold it again until the start-up options appear, and choose macOS. If the Mac no longer
starts, a second Mac can *revive* it with Apple Configurator, which keeps your files. A *restore* erases them.

## Firmware files

Wi-Fi, Bluetooth and the trackpad need Apple's firmware. Take it from your own Mac, and do not share it.
