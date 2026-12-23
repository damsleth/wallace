# Updating Wallace

Not released yet. Tested in a virtual machine, with the power cut at many points. On our Mac the updates came from a USB stick so far.

## Update

    wallace update

Keep the charger in. It asks for your password, shows what changes, and goes on when you answer `y`. Then restart.

- A version is one signed set of all programs, named by its date. We plan one a month, and one in between for a serious security hole.
- `wallace status` says whether there is a new one. `sudo pacman -Syu` stays on the version you have.
- **"STOP: the libraries above are gone after this update"?** The screen may stay dark after a restart. First put back the packages it names.

## Go back to an older copy

Each update first keeps a copy of the system. If the new version does not work:

1. Restart. When the bird has been on the screen for five seconds, press an arrow key again and again until the start menu opens.
   It is there only for the bird's last two seconds. If the start stops instead, you pressed too early: hold the power button until
   the Mac is off, and try again.
2. Choose the newest "Wallace, before the update of" with a date and a time.
3. If all is well there, run `wallace rollback` and restart. Without it, the next restart starts the new version again.

- **The copy is no backup:** your own files in `/home` are not in it, and stay as they are.
- Wallace keeps three copies. The system you leave is one of them, "before the rollback of" and the date.

## If the power goes during an update

Run `wallace update` again before you install anything else, with the charger in. Half of the update can be missing even if the Mac starts as
usual.

**The Mac does not start, there is no Wi-Fi, or the update stops again?** [Go back](#go-back-to-an-older-copy) to the copy with the date and time
of this update, with `wallace rollback`, and update again after the restart. If there is no such copy, nothing had changed yet.

If the power goes during `wallace rollback`, start the Mac and run it again.

Some updates also change the programs that start the Mac. If the Mac is turned off before the first desktop after that, it goes back to the old
ones; `sudo update-aura --retry` and a restart try again.

## If an update stops

| It says | Do this |
|---|---|
| another program is installing or removing software | Wait until it is done. If there is none, restart. Do not delete the lock by hand |
| cannot read the channel | Check the internet, and try later |
| the EFI partition has room for … MB | An old file of yours is on it. `sudo du -h /boot/efi` shows what is there |
| this is an older copy, started from the boot menu | `wallace rollback` to keep it, or restart |

## Channels

`stable`, which you have, is tested on a Mac. `edge` is newer and is not: it can stop Wallace from starting. The line `CHANNEL=` in
`/etc/wallace/update.conf` chooses. From `edge` you can go back to `stable` only when that has caught up.

## Your password

One password unlocks the disk and signs you in. This changes both; the recovery key stays the same:

    wallace passwd

`passwd` changes only the one you sign in with; `wallace passwd` then makes them one again.

**Forgotten?** With the recovery key from the first start:

1. Start the [rescue system](#if-the-desktop-does-not-start), and type the recovery key where it asks for your password.
2. Type `new` and press Enter. It asks twice for a new password, and then for the recovery key.
3. Press Enter, sign in with the new password, and type `sudo reboot`.

Passwords that programs had saved for you stay locked with the old one. Without the password and the key, nobody can open the disk. You can then
only [remove Wallace](remove.md) or install it again.

## If the desktop does not start

In the [start menu](#go-back-to-an-older-copy), choose "Rescue", the last entry. Type your password, press Enter, and sign in. You get a text screen,
where `sudo` and `wallace passwd` work. `sudo reboot` starts the normal system.

If the system itself is broken, [go back to an older copy](#go-back-to-an-older-copy).
