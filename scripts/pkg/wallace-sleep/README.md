# wallace-sleep

Sleep is on: the lid, the power key and `systemctl suspend`. `wallace-sleep.service` sets it at every boot, in `/run/systemd`, unless
the owner has run `wallace-sleep off`. The usage is in the head of `root/usr/bin/wallace-sleep`.

It is off, and the lid only locks, on a kernel or device tree without the sleep parts, such as `linux-wallace` 7.3.0.beta3.1-5: a sleep there
could cut the power of a display processor that is still running and restart the Mac.
`systemd.mask=sleep.target` or `systemd.mask=suspend.target` in the boot arguments keeps it off too.

`sleep.target` requires `wallace-sleep-pre.service`: it locks the session (`loginctl lock-sessions`, swayidle answers with `wallace-lock`) and
quiets the wake sources on PCI and USB.

State in `/var/lib/wallace`: `sleep-off`, `sleep-hung` (a test that did not come back). Test on any host: `scripts/t6040-test-wallace-sleep.sh`.
