# b4/nvme-fwabi (2026-08-06)

Authorship: 0002–0006 Sven Peter.

"Apple NVMe fixes for macOS 15+ firmware / M4 support", exported with
`git format-patch dc59e4fea9..2d2b34f0d8` (kept as authored). 0007 "Drop the
PRP null check chicken bit" is left out: Wallace's base already comments that
write out (apple.c:1181), so it does not apply and is not needed.

Applied by `scripts/t6040-kbuild.sh` with `NVME_FWABI=1`, before Wallace's
own NVMe patches (ioq-size, force-clean, threaded-irq apply on top; checked on
6d2e54a0d). Replaces NVME_FLUSH_NODMA / NVME_FLUSH_TCB / NVME_FLUSH_MACOS;
`NVME_FLUSH_X20=1` adds the speculative 0x20 Flush option
(`t6040-nvme-apple-flush-x20-on-fwabi.patch`). Ticket 5023/5047.
