# Known issues

As of 2026-12-23. The [README](../README.md#what-works) says what works and what is not tried yet; this page has the rest.

## Hardware

- HDMI, on an older kernel: the picture dropped for a second when a monitor was plugged in. We do not know why. A 4K monitor, two monitors, and
  starting with the cable in are not tried yet.
- Wait a minute after a start, or after you plug in a monitor, before you close the lid. A sleep at that moment can restart the Mac.
- There is no hibernation: when the battery is empty, what you had not saved is gone.
- Linux cannot change the fans' speed. The Mac controls them.

## Your files

- What happens to files on the SSD when the power goes is untested on a real Mac. Keep a backup of your Linux files. The copies that
  [updates](updating.md) make do not have them.
- If you lose the password and the recovery key, your files are gone.

## Installing and starting

- One Mac has been installed with the installer so far. It needs macOS 26.6.2 or later.
- To change the size of Wallace later, remove it and install it again.
- The Recovery step lowers the start-up security for Wallace, not for macOS. Your disk is encrypted, but someone who has your Mac in hand could
  change the parts that start before it asks for the password.
- Programs made for Intel or AMD processors do not run.

Anything else: the [open issues](https://github.com/damsleth/wallace/issues), then [tell us](../CONTRIBUTING.md).
