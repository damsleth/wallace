# Using Wallace

Not released yet. What works: [README](../README.md#what-works) and [known issues](known-issues.md).

Windows stand side by side in a row that runs on past the edge of the screen.

## The keys you need first

| Keys | |
|---|---|
| Cmd+Shift+O | all keys |
| Cmd+Space | the menu: programs, Wi-Fi, Bluetooth, theme, update, power. The bird in the bar opens it too |
| Cmd+Return, Cmd+B, Cmd+E | terminal, browser, files |
| Cmd+Left, Cmd+Right | the next window. Three fingers on the trackpad do it too |
| Cmd+Shift+Q | close the window (not Cmd+Q) |
| Cmd+R, Cmd+F | width of the window, full screen |
| Ctrl+Cmd+Q | lock the screen. It locks by itself after 5 minutes |
| Ctrl+Shift+Cmd+3, 4, 5 | screenshot of the screen, a part, a window, to `~/Pictures/Screenshots` |
| Ctrl+C, Ctrl+V | copy, paste. In the terminal with Shift |
| Option | the third sign on a key, such as `@` or `\|` |

## Set up more

`wallace setup` asks about Wi-Fi, GitHub, your dotfiles and git. One step alone: `wallace setup fingerprint` (Touch ID), `wifi`, `github`, `dotfiles`,
`git`, `keyboard`, `language` or `timezone`. A new keyboard changes the disk's password screen too: symbols in your password may then be on other keys.

## Programs

Take the first place that has your program:

| From | Install | Update |
|---|---|---|
| Our own set: about a thousand packages, tested together, such as LibreOffice, Thunderbird and GIMP | `sudo pacman -Sy`, `pacman -Ss <word>` to search, `sudo pacman -S <name>` | `wallace update` |
| Their makers: Claude Code, Codex, OpenCode, 1Password and its command `op` | `wallace extras` | `wallace extras update` |
| [Flathub](https://flathub.org): about 3,000 programs, such as Chrome, VS Code and Signal. Not Discord, Spotify or Blender | `wallace software flatpak` once, then log out and in. `flatpak install flathub <name>` | `flatpak update` |
| Arch Linux ARM: about 13,000 packages, not tested with Wallace | `wallace software live on`, then `sudo pacman -S <name>` | `wallace update` |

- A package of Arch Linux ARM that needs a newer version of one of ours is refused: answer No when pacman asks to remove
  `wallace-tested-versions`. `wallace software` shows what you have from there; `wallace software live off` turns it off.
- Do not add other package sources by hand: the next update can then fail or break the desktop.
- Packages, services and folders called `aurora-…` are the hardware support that Wallace is built on, from the [Aurora](https://github.com/aurora-silicon) project.
- To print, install `cups` and `system-config-printer`, and run `sudo systemctl enable --now cups`. Not tried with a printer yet.

## Sleep

Close the lid or press the power key: the Mac locks and sleeps. Open the lid or press a key to wake it. It uses about 1.7 W asleep, so shut it down
if you leave it for days. `sudo wallace-sleep off` turns sleep off, `on` turns it on again.

## Start macOS

- **Once:** shut down, hold the power button until the startup options appear, and choose **Macintosh HD**.
- **Always:** start macOS like that, then choose it in System Settings → General → Startup Disk. For Wallace, hold the power button in the same way
  and choose **Wallace**.

## Battery and charging

Wallace stops charging at 80 %, which is easier on the battery. For 100 %, empty this file and restart:

    sudo truncate -s 0 /etc/udev/rules.d/61-wallace-charge-limit.rules

## USB, and the disk of macOS

- Eject a USB stick in Files before you pull it out.
- Files hides the parts of the disk that belong to macOS. Do not write to them from Linux.

## Sound, camera and films

- The speakers play after a check at the first start, which needs the internet. `wallace speakers off` turns them off, `on` turns them on again.
- `wallace-camera test` films for three seconds and leaves a picture in `/tmp/wallace-camera.jpg`. The green light is on while a program uses the
  camera.

## Your own settings

Updates leave these alone: `~/.config/niri/local.kdl` for keys and windows, `~/.config/kitty/kitty.conf` for the terminal.

## When something is wrong

- **A program hangs:** Ctrl+Cmd+F2 opens a text login. Cmd+Left goes back to the desktop.
- **The whole screen is frozen:** hold the power button until the Mac is off. What you had not saved is gone.
- **The right password does not sign you in:** after three wrong ones the account is locked for ten minutes.
- **Broken since an update:** [go back to the older copy](updating.md#go-back-to-an-older-copy).
- **It does not start:** [what to do](install-problems.md#wallace-does-not-start).
- **Anything else:** [report it](../CONTRIBUTING.md) with what `wallace status` shows.
