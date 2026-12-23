# Something went wrong

## In the installer

- **"Waiting for Wi-Fi or Ethernet…"** also comes on a phone's hotspot and in Low Data Mode. Use other Wi-Fi or a cable.
- **"Couldn't prepare to shut down":** do not shut down. **Show Details** says what is wrong.
- **Shrinking macOS** can take 30 to 60 minutes on a full disk.

## The installation stopped half-way

1. Open Wallace Installer again. It goes on where it stopped, or offers **Erase…** beside what it left. If it says "The installer helper stopped",
   click **Start helper**.
2. No button, but an "APFS container" of about 6 GB that you do not know? Choose **Installation → Erase Linux…** in the menu bar.
3. If the app says "this Mac has no record that this app made it", it does not erase it. You can:
   1. Write down the names and sizes that the app shows, for example `disk0s5`, 6 GB.
   2. Open Disk Utility. Choose **View → Show All Devices**, click the internal disk at the top, then **Partition**.
      <!-- open: the buttons in Disk Utility, and whether it shows the startup part of 1 GB -->
   3. Click a part only if you wrote down its size **and** it is not Macintosh HD. Click **−**, then **Apply**.
   4. Not sure? Leave it, and [ask](#get-help). What is left does no harm.

## After you shut down

- **"macOS needs to be reinstalled":** do not reinstall. Hold the power button until the Mac is off, then hold it again until you see "Loading
  startup options".
- **"Open this installation's paired Recovery"** or **"Start Recovery with the power button":** click **Set Startup Disk and Shut Down** and type
  your password. When the Mac is off, do [part 2](install.md#2-approve-wallace) again.

## The power went during the first start

Start the Mac again. The encryption goes on where it stopped.

## Wallace does not start

Stop when one helps.

1. Hold the power button until the Mac is off. Then hold it again until the startup options appear, and choose macOS.
2. After an update: [go back to the older copy](updating.md#go-back-to-an-older-copy).
3. In macOS, open Wallace Installer. Click **⋯** beside Wallace, then **Update Boot Loader…**. Your Linux files stay. Then do
   [part 2](install.md#2-approve-wallace); the button is called **Update** there.
4. **Reset…** in the same menu installs Wallace again. **It deletes all your Linux files.**

**No startup options at all?** A second Mac has to revive this one: [Apple's guide](https://support.apple.com/en-gb/108900). Choose **Revive**.
Restore erases the whole disk, macOS too.

## Get help

In the installer, ⌘L opens the log and ⌘S saves it. It is also in `~/Library/Logs/Wallace Installer/installer.log`. It can contain the names of
your disks and of your account, so read it before you share it. Then [open an issue](https://github.com/damsleth/wallace/issues): say which step
you were at and what was on the screen.
