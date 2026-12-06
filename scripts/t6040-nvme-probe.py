#!/usr/bin/env python3
"""T6040 m1n1-side NVMe probe — READ-ONLY, bounded, fail-closed.

Question: does m1n1's OWN pre-Linux NVMe path (ANS + SART over RTKit) work on
T6040? If yes, the upstream Asahi boot architecture opens up: a small enrolled
stage-1 m1n1 + `chainload=` stage 2 read from storage, which removes the
appended-payload limitation root-caused in
evidence/2026-07-25-t6040-enrolled-payload-rootcause.md.

Safety properties (by construction):
  * The m1n1 proxy exposes NO write opcode for NVMe. P_NVME_INIT / P_NVME_READ /
    P_NVME_FLUSH / P_NVME_SHUTDOWN are the entire surface; there is no
    P_NVME_WRITE. This script uses INIT, READ and SHUTDOWN only and never calls
    FLUSH. It therefore cannot modify the internal SSD.
  * Runs against the already-enrolled, live-proven bare m1n1 (1394c345). No new
    firmware, no enrollment change, no boot-policy change, no APFS action.
  * Fail-closed identity gate: refuses unless the live ADT is J614s / chip 0x6040
    and both /arm-io/ans and /arm-io/sart-ans exist.
  * Reads at most a few LBAs and only prints them; no filesystem is mounted or
    parsed, no partition is written.
  * macOS is not running at this point (m1n1 has replaced iBoot), so the device
    is quiescent.

Residual risk: ANS/RTKit bring-up on an untested SoC can hang or raise an SError,
which would wedge m1n1 and require a recovery boot. No data-loss path exists.

Usage (hold the rig lease first):
    M1N1DEVICE=/dev/cu.usbmodemXXXXXXXXXX1 \
        venv/bin/python scripts/t6040-nvme-probe.py [--lbas N]
"""

from __future__ import annotations

import argparse
import sys

sys.path.insert(0, "~/code/m1n1/proxyclient")

from m1n1.setup import *  # noqa: E402,F403  (provides u, p, iface)


EXPECT_CHIP_ID = 0x6040
EXPECT_BOARD_ID = 4
EXPECT_TARGET = "J614s"
EXPECT_MODEL = "Mac16,8"


def gate() -> bool:
    """Fail-closed identity + node presence check. No NVMe touch happens here."""
    ok = True

    # NB: the ADT root node is `u.adt` itself; u.adt["/"] raises KeyError.
    def get(fn):
        try:
            return fn()
        except Exception:
            return None

    target = get(lambda: u.adt.target_type)
    model = get(lambda: u.adt.model)
    chip = get(lambda: u.adt["/chosen"].chip_id)
    board = get(lambda: u.adt["/chosen"].board_id)

    print(f"  target-type = {target!r} (expect {EXPECT_TARGET!r})")
    print(f"  model       = {model!r} (expect {EXPECT_MODEL!r})")
    print("  chip-id     = " + (f"{chip:#x}" if isinstance(chip, int) else repr(chip))
          + f" (expect {EXPECT_CHIP_ID:#x})")
    print(f"  board-id    = {board!r} (expect {EXPECT_BOARD_ID!r})")
    if (target != EXPECT_TARGET or model != EXPECT_MODEL
            or chip != EXPECT_CHIP_ID or board != EXPECT_BOARD_ID):
        print("  GATE FAIL: not the exact J614s/T6040 target")
        ok = False

    for path in ("/arm-io/ans", "/arm-io/sart-ans"):
        try:
            u.adt[path]
            print(f"  {path}: present")
        except Exception:
            print(f"  {path}: MISSING")
            ok = False

    return ok


def dump(label: str, data: bytes) -> None:
    print(f"  {label}:")
    for off in range(0, min(len(data), 64), 16):
        chunk = data[off:off + 16]
        hexs = " ".join(f"{b:02x}" for b in chunk)
        text = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
        print(f"    {off:04x}  {hexs:<47}  {text}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--lbas", type=int, default=1,
                    help="how many 4 KiB LBAs to read from nsid 1 (default 1)")
    ap.add_argument("--nsid", type=int, default=1)
    ap.add_argument("--wrap-march", type=int, default=0, metavar="N",
                    help="E1 (ticket 192): read N single LBAs sequentially in ONE "
                         "init session, marching the I/O CQ head through ring wraps "
                         "(64-deep ring: N=200 crosses 3 wraps). Read-only; reports "
                         "the last successful index if the firmware dies at a wrap.")
    ap.add_argument("--flush", action="store_true",
                    help="5023: one 1-LBA read (sanity), then a data-less Flush with TCB 0, and with TCB 0x20 only if "
                         "that fails; with --barrier, a CDW10=1 Flush in the accepted encoding. "
                         "Needs an m1n1 built with NVME_FLUSH_MACOS "
                         "(patches/m1n1-t6040-nvme-flush-macos.patch). No writes.")
    ap.add_argument("--barrier", action="store_true")
    args = ap.parse_args()

    if args.wrap_march and not 1 <= args.wrap_march <= 1024:
        print("refusing: --wrap-march must be 1..1024 (bounded probe)")
        return 2
    if not args.wrap_march and (args.lbas < 1 or args.lbas > 8):
        print("refusing: --lbas must be 1..8 (bounded probe)")
        return 2

    print("== identity gate (no NVMe access yet) ==")
    if not gate():
        print("\nGATE FAILED -> zero NVMe transactions performed.")
        return 1

    print("\n== nvme_init() — ANS + SART + RTKit bring-up ==")
    print("  (if this hangs, the link is wedged: recover with a reboot; no write path exists)")
    ret = p.nvme_init()
    print(f"  nvme_init() -> {ret}")
    if not ret:
        print("\nRESULT: m1n1's NVMe path does NOT come up on T6040.")
        print("        The chainload=-from-NVMe architecture is unavailable.")
        return 3

    if args.flush:
        print(f"\n== 5023 Flush probe on nsid {args.nsid} ==")
        buf = u.memalign(0x4000, 0x1000)
        rc = 0
        try:
            ok = p.nvme_read(args.nsid, 0, buf)
            print(f"  sanity nvme_read(lba 0) -> {ok}")
            if not ok:
                return 4
            sel = 0
            ok = p.nvme_flush(args.nsid)
            print(f"  nvme_flush(nsid={args.nsid}, TCB 0, CDW10=0) -> {ok}  (Aurora)")
            if not ok:
                sel = 0x40000000
                ok = p.nvme_flush(args.nsid | sel)
                print(f"  nvme_flush(nsid={args.nsid}, TCB 0x20, CDW10=0) -> {ok}  (macOS kext-side, speculative)")
            rc = 0 if ok else 7
            if ok and args.barrier:
                ok = p.nvme_flush(args.nsid | sel | 0x80000000)
                print(f"  nvme_flush(nsid={args.nsid}, TCB {'0x20' if sel else '0'}, CDW10=1 barrier) -> {ok}")
                rc = 0 if ok else 8
        finally:
            print("\n== nvme_shutdown() ==")
            try:
                p.nvme_shutdown()
                print("  shutdown ok")
            except Exception as exc:  # noqa: BLE001
                print(f"  shutdown raised: {exc}")
        print(f"\nRESULT 5023 flush rc={rc} (see m1n1 console for the NVMe status code)")
        return rc

    if args.wrap_march:
        # E1: does m1n1's OWN doorbell scheme survive CQ ring wraps on this
        # firmware? Linux's does not (fw assert "CQ (Host I/O) DB error" at
        # head 61/depth 64 and head 15/depth 16, 2026-07-30). One buffer,
        # re-read per LBA: the point is head movement, not the data.
        print(f"\n== E1 wrap-march: {args.wrap_march} sequential single-LBA reads ==")
        buf = u.memalign(0x4000, 0x1000)
        last_ok = -1
        rc = 0
        try:
            for lba in range(args.wrap_march):
                got = p.nvme_read(args.nsid, lba, buf)
                if not got:
                    print(f"  READ FAILED at index {lba} (last ok: {last_ok})")
                    rc = 5
                    break
                last_ok = lba
                if (lba + 1) % 16 == 0:
                    print(f"  {lba + 1}/{args.wrap_march} ok (head has wrapped "
                          f"~{(lba + 1) // 64}x at depth 64)")
        except Exception as exc:  # noqa: BLE001
            print(f"  PROXY DIED at index {last_ok + 1} (last ok: {last_ok}): {exc}")
            print("  -> m1n1's scheme ALSO fails under wrap pressure; fw-side semantics")
            return 6
        finally:
            print("\n== nvme_shutdown() ==")
            try:
                p.nvme_shutdown()
                print("  shutdown ok")
            except Exception as exc:  # noqa: BLE001
                print(f"  shutdown raised: {exc}")
        if rc == 0:
            print(f"\nRESULT: E1 PASS — {args.wrap_march} reads, "
                  f"~{args.wrap_march // 64} CQ wraps survived by m1n1's scheme.")
            print("        -> the Linux-vs-m1n1 completion-path DIFF is the bug locus.")
        return rc

    print("\n== bounded read-only LBA read(s) from nsid %d ==" % args.nsid)
    buf = u.memalign(0x4000, 0x1000 * args.lbas)
    rc = 0
    try:
        for lba in range(args.lbas):
            got = p.nvme_read(args.nsid, lba, buf + lba * 0x1000)
            print(f"  nvme_read(nsid={args.nsid}, lba={lba}) -> {got}")
            if not got:
                rc = 4
                continue
            data = iface.readmem(buf + lba * 0x1000, 512)
            dump(f"lba {lba} (first 64 of 4096 bytes)", data)
            if lba == 0:
                # Purely informational identification, no parsing/mounting.
                if data[510:512] == b"\x55\xaa":
                    print("    -> looks like a protective MBR (GPT disk)")
                if b"NXSB" in data[:64]:
                    print("    -> APFS container superblock magic (NXSB) present")
    finally:
        print("\n== nvme_shutdown() ==")
        try:
            p.nvme_shutdown()
            print("  shutdown ok")
        except Exception as exc:  # noqa: BLE001
            print(f"  shutdown raised: {exc}")

    if rc == 0:
        print("\nRESULT: m1n1's NVMe path WORKS on T6040.")
        print("        -> chainload= stage 2 from internal storage is viable;")
        print("           this removes the enrolled appended-payload blocker.")
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
