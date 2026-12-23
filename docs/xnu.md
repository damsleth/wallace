# Darwin beside Linux (`wallace xnu`)

Not released: the files it needs are not published. It has run only in a virtual machine on an M4 Pro.

XNU is the kernel of macOS. `wallace xnu` runs it inside Linux, built from the source that Apple publishes, with the command line of
[PureDarwin](https://github.com/PureDarwin/PureDarwin). There is no desktop, and no Mac app runs in it.

- **It can crash the Mac.** What you have not saved is then lost.
- XNU runs with the same rights as Linux's own kernel: whoever is root in Darwin can do anything to Linux.
- Linux marks itself as "tainted" until the next restart. Say so in a bug report.
- It takes about 650 MB, and sets 4 GB of memory aside. Linux uses that memory until Darwin starts.
- It has no network. It is shut down when the Mac goes to sleep or gets too hot.

## Commands

    sudo pacman -S wallace-xnu      installs the command
    wallace xnu build               fetches the parts, and builds two kernel modules on your Mac
    wallace xnu enable              sets the memory aside; then restart
    wallace xnu start               starts Darwin, after a question
    wallace xnu shell               a shell in it; "exit" leaves
    wallace xnu status              what is built and running
    wallace xnu stop
    wallace xnu disable             gives the memory back at the next restart, and keeps the rest
    wallace xnu remove              takes all of it away again, also what you kept in it

## Who made what, and the licences

The idea and the two modules come from [xnulinux](https://github.com/bigptr/xnulinux), with changes for this Mac.

| Part | Comes from | Licence |
|---|---|---|
| `fki.ko`, the side towards Linux | xnulinux, changed by us; given out as source only | GPL-2.0-only |
| `xnu.ko`, which loads XNU | xnulinux, changed by us; given out as source only | APSL-2.0 |
| XNU and its drivers | Apple's published source, built by us | APSL-2.0, BSD, CDDL-1.0, Apache-2.0 |
| zsh, with ncurses in it | their makers' source, built by us | their own, MIT-X11 |
| the terminal, and the layout of the disk | us | BSD-2-Clause, GPL-2.0-only, Unicode-3.0 |
| the first program, the small commands, all libraries | PureDarwin's own release, fetched from their page by your Mac | many; see the notices in their release |
| the command `wallace xnu` | us | MIT |

The licences of the two modules may not fit together in one finished program. So we give out only their source, in two packages, and your own Mac
builds them. After `wallace xnu build` the licence texts are in `/var/lib/wallace-xnu/notices`.
