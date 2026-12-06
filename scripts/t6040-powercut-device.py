#!/usr/bin/env python3
"""Power-cut durability kit, device side (runs ON the M4 under Linux). Gate for wallace.writeback=1 (bundle-2*).

Design: an fsync'd, sequence-numbered append log plus a small ext4 metadata churn
(create, fsync, rename, unlink, dir fsync), with every acknowledged record streamed off-box BEFORE the next write,
so the M1 side knows exactly what was promised when CJ cuts power (hold the power button: a true power-off,
not a warm reset; m1n1's next-boot "adopting live ANS" quiesce could flush a warm-reset cache).

Subcommands:
  arm <wt|wb0|wb1000>   set NVMe write_cache and nvme_apple.flush_interval.
  write --tag T         create a fresh run directory and write fsync'd records, metadata and bulk files.
  verify --tag T        verify that run after reboot and report filesystem messages.

Writes: only a fresh /mnt/powercut/T, the scratch image /mnt/linux/powercut.img,
and the two sysfs knobs in `arm`.
No SPMI, no SMC, no MMIO. Never run `arm wb*` on a kernel whose Flush is rejected (pre-fwabi): the arm refuses if
`nvme flush` fails.
"""
import argparse
import json
import os
import struct
import re
import stat
import subprocess
import sys
import time
import zlib

REC = 4096
HDR = struct.Struct("<8sQQI")  # magic, seq, ns, crc32(payload)
MAGIC = b"WLPCUT01"
WC = "/sys/block/nvme0n1/queue/write_cache"
FI = "/sys/module/nvme_apple/parameters/flush_interval"
ARMS = {"wt": ("write through", None), "wb0": ("write back", 0), "wb1000": ("write back", 1000)}


def payload(seq):
    # Deterministic, seq-dependent content, so a stale or misplaced block is detectable.
    return (struct.pack("<Q", seq) * ((REC - HDR.size) // 8 + 1))[:REC - HDR.size]


def record(seq):
    p = payload(seq)
    return HDR.pack(MAGIC, seq, time.time_ns(), zlib.crc32(p)) + p


def fsync_dir(d):
    fd = os.open(d, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def cmd_arm(a):
    wc, fi = ARMS[a.arm]
    if wc == "write back":
        r = subprocess.run(["nvme", "flush", "/dev/nvme0n1", "-n", "1"], capture_output=True, text=True)
        if r.returncode != 0:
            raise SystemExit(f"refusing write back: nvme flush failed ({r.stdout}{r.stderr})")
    if fi is not None:
        open(FI, "w").write(f"{fi}\n")
    open(WC, "w").write(wc + "\n")
    got = (open(WC).read().strip(), open(FI).read().strip())
    print(json.dumps({"arm": a.arm, "write_cache": got[0], "flush_interval": got[1]}))
    if got[0] != wc or (fi is not None and got[1] != str(fi)):
        raise SystemExit("arm not applied")


def cmd_write(a):
    d = run_dir(a.tag, fresh=True)
    os.mkdir(os.path.join(d, "meta"))
    os.mkdir(os.path.join(d, "bulk"))
    fsync_dir(d)
    log = os.open(os.path.join(d, "log.bin"), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)
    fsync_dir(d)
    seq = 0
    def rd(f):
        try:
            return open(f).read().strip()
        except OSError:
            return None
    info = {"start_seq": seq, "write_cache": rd(WC), "flush_interval": rd(FI), "uname": os.uname().release}
    print("START " + json.dumps(info), flush=True)
    meta = os.path.join(d, "meta")
    bulk = os.path.join(d, "bulk")
    while True:
        if os.write(log, record(seq)) != REC:
            raise OSError("short record write")
        os.fsync(log)
        print(f"ACK {seq}", flush=True)
        if seq % 16 == 0:
            tmp = os.path.join(meta, f".tmp-{seq}")
            with open(tmp, "wb") as f:
                f.write(struct.pack("<Q", seq) * 64)
                f.flush()
                os.fsync(f.fileno())
            os.rename(tmp, os.path.join(meta, f"m-{seq:012d}"))
            old = os.path.join(meta, f"m-{seq - 16 * 32:012d}")
            if os.path.exists(old):
                os.unlink(old)
            fsync_dir(meta)
            print(f"META {seq}", flush=True)
        if seq % 64 == 0:
            # Atomic slot replace (temp, fsync, rename, dir fsync): a slot always holds an intact old or new image,
            # so a cut during a not-yet-acknowledged rewrite cannot look like a durability failure.
            p = os.path.join(bulk, f"b-{(seq // 64) % 8}")
            with open(p + ".tmp", "wb") as f:
                f.write(struct.pack("<Q", seq) * (1 << 17))  # 1 MiB
                f.flush()
                os.fsync(f.fileno())
            os.rename(p + ".tmp", p)
            fsync_dir(bulk)
            print(f"BULK {seq}", flush=True)
        seq += 1


def open_regular(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise SystemExit(f"refusing: {path} is not a regular file")
    return os.fdopen(fd, "rb")


def cmd_verify(a):
    d = run_dir(a.tag)
    for subdir in ("meta", "bulk"):
        path = os.path.join(d, subdir)
        if os.path.islink(path) or not os.path.isdir(path):
            raise SystemExit(f"refusing: invalid run directory {path}")
    last_ok, bad = -1, []
    with open_regular(os.path.join(d, "log.bin")) as f:
        size = os.fstat(f.fileno()).st_size
        n = size // REC
        for i in range(n):
            blk = f.read(REC)
            magic, seq, _ns, crc = HDR.unpack_from(blk)
            ok = magic == MAGIC and seq == i and crc == zlib.crc32(blk[HDR.size:]) and blk[HDR.size:] == payload(i)
            if ok and last_ok == i - 1:
                last_ok = i
            elif not ok:
                bad.append(i)
    meta = sorted(os.listdir(os.path.join(d, "meta")))
    meta_bad = []
    for m in meta:
        if m.startswith(".tmp-"):
            continue
        s = int(m[2:])
        with open_regular(os.path.join(d, "meta", m)) as f:
            if f.read() != struct.pack("<Q", s) * 64:
                meta_bad.append(m)
    bulk = {}
    for b in sorted(x for x in os.listdir(os.path.join(d, "bulk")) if not x.endswith(".tmp")):
        with open_regular(os.path.join(d, "bulk", b)) as f:
            blob = f.read()
        s = struct.unpack_from("<Q", blob)[0] if len(blob) >= 8 else None
        bulk[b] = {"seq": s, "size": len(blob), "uniform": s is not None and blob == struct.pack("<Q", s) * (len(blob) // 8)}
    dm = subprocess.run(["dmesg"], capture_output=True, text=True)
    if dm.returncode:
        raise SystemExit(f"dmesg failed: {dm.stderr}")
    ext4 = [l for l in dm.stdout.splitlines()
            if "EXT4-fs" in l or "exfat" in l.lower() or "i/o error" in l.lower()
            or "blk_update_request" in l.lower()
            or ("nvme" in l.lower() and re.search(r"error|fail|timeout", l, re.I))]
    meta_max = max([int(m[2:]) for m in meta if m.startswith("m-")], default=-1)
    print(json.dumps({"records_in_file": n, "last_contiguous_valid": last_ok, "bad_records": bad[:50],
                      "bad_count": len(bad), "tail_partial_bytes": size % REC,
                      "meta_files": [m for m in meta if m.startswith("m-")], "meta_max_seq": meta_max,
                      "meta_tmp_leftovers": [m for m in meta if m.startswith(".tmp-")],
                      "meta_bad": meta_bad, "bulk": bulk, "dmesg_fs": ext4}, indent=1))


SCRATCH_IMG = "/mnt/linux/powercut.img"
SCRATCH_MNT = "/mnt/powercut"
PART = "/dev/nvme0n1p3"
PART_TYPE = "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7"
PART_UUID = "00000000-0000-4000-8000-000000000006"
IMAGE_SIZE = 1 << 30


def command(*args):
    return subprocess.run(args, capture_output=True, text=True)


def must(*args):
    r = command(*args)
    if r.returncode:
        raise SystemExit(f"{' '.join(args)} failed: {r.stderr or r.stdout}")
    return r.stdout.strip()


def mount_at(path):
    r = command("findmnt", "-rn", "-M", path, "-o", "SOURCE,FSTYPE")
    if r.returncode == 1:
        return None
    if r.returncode:
        raise SystemExit(f"findmnt failed: {r.stderr}")
    fields = r.stdout.strip().split()
    if len(fields) != 2:
        raise SystemExit(f"ambiguous mount at {path}")
    return fields


def blkid(path, key):
    return must("blkid", "-p", "-s", key, "-o", "value", path)


def check_partition():
    if os.path.realpath("/mnt/linux") != "/mnt/linux":
        raise SystemExit("refusing: /mnt/linux is a symlink")
    mount = mount_at("/mnt/linux")
    if not mount or os.path.realpath(mount[0]) != PART or mount[1] != "exfat":
        raise SystemExit("refusing: /mnt/linux is not mounted from nvme0n1p3 exfat")
    expected = {"PART_ENTRY_TYPE": PART_TYPE, "PART_ENTRY_UUID": PART_UUID,
                "TYPE": "exfat", "LABEL": "linux"}
    for key, value in expected.items():
        if blkid(PART, key).lower() != value:
            raise SystemExit(f"refusing: {PART} {key} mismatch")


def check_image():
    if os.path.realpath(SCRATCH_IMG) != SCRATCH_IMG:
        raise SystemExit("refusing: scratch image is a symlink")
    st = os.stat(SCRATCH_IMG, follow_symlinks=False)
    if not stat.S_ISREG(st.st_mode) or st.st_size != IMAGE_SIZE:
        raise SystemExit("refusing: scratch image is not a 1 GiB regular file")
    if must("findmnt", "-rn", "-T", SCRATCH_IMG, "-o", "TARGET") != "/mnt/linux":
        raise SystemExit("refusing: scratch image is not directly on /mnt/linux")
    if blkid(SCRATCH_IMG, "TYPE") != "ext4" or blkid(SCRATCH_IMG, "LABEL") != "wl-powercut":
        raise SystemExit("refusing: scratch image filesystem identity mismatch")


def check_mount():
    if os.path.realpath(SCRATCH_MNT) != SCRATCH_MNT:
        raise SystemExit("refusing: scratch mountpoint is a symlink")
    mount = mount_at(SCRATCH_MNT)
    if not mount or not re.fullmatch(r"/dev/loop[0-9]+", mount[0]) or mount[1] != "ext4":
        raise SystemExit("refusing: scratch is not an ext4 loop mount")
    try:
        loops = json.loads(must("losetup", "--json", "--output", "NAME,BACK-FILE,OFFSET,SIZELIMIT", mount[0]))["loopdevices"]
        loop = loops[0]
        if (len(loops) != 1 or loop["name"] != mount[0] or int(loop["offset"]) != 0
                or int(loop["sizelimit"]) != 0 or not os.path.samefile(loop["back-file"], SCRATCH_IMG)):
            raise ValueError("wrong backing image or extent")
        associated = json.loads(must("losetup", "--json", "--associated", SCRATCH_IMG))["loopdevices"]
        if len(associated) != 1 or associated[0]["name"] != mount[0]:
            raise ValueError("additional or missing loop attachment")
    except (ValueError, KeyError, IndexError, TypeError, OSError) as e:
        raise SystemExit(f"refusing: scratch loop identity mismatch: {e}")


def check_scratch():
    check_partition()
    check_image()
    check_mount()


def check_no_loops():
    try:
        loops = json.loads(must("losetup", "--json", "--associated", SCRATCH_IMG))["loopdevices"]
        if not isinstance(loops, list):
            raise ValueError("invalid loop list")
    except (ValueError, KeyError, TypeError) as e:
        raise SystemExit(f"refusing: cannot inspect scratch loops: {e}")
    if loops:
        raise SystemExit("refusing: scratch image is attached to another loop device")


def valid_tag(tag):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", tag):
        raise argparse.ArgumentTypeError("tag must be 1-64 letters, digits, underscores or hyphens")
    return tag


def run_dir(tag, fresh=False):
    valid_tag(tag)
    check_scratch()
    d = os.path.join(SCRATCH_MNT, tag)
    if fresh:
        os.mkdir(d)
        fsync_dir(SCRATCH_MNT)
    elif os.path.islink(d) or not os.path.isdir(d):
        raise SystemExit("refusing: run directory missing or symlinked")
    return d


def cmd_scratch_setup(a):
    check_partition()
    if os.path.realpath(SCRATCH_MNT) != SCRATCH_MNT:
        raise SystemExit("refusing: scratch mountpoint is a symlink")
    if not os.path.lexists(SCRATCH_IMG):
        if mount_at(SCRATCH_MNT) is not None:
            raise SystemExit("refusing: scratch mount exists without its image")
        fd = os.open(SCRATCH_IMG, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        try:
            os.ftruncate(fd, IMAGE_SIZE)
        finally:
            os.close(fd)
        must("mkfs.ext4", "-q", "-F", "-O", "metadata_csum", "-L", "wl-powercut", SCRATCH_IMG)
    check_image()
    os.makedirs(SCRATCH_MNT, exist_ok=True)
    if mount_at(SCRATCH_MNT) is None:
        check_no_loops()
        must("mount", "-o", "loop", SCRATCH_IMG, SCRATCH_MNT)
    check_mount()
    print(json.dumps({"scratch": SCRATCH_IMG, "mounted": SCRATCH_MNT}))


def cmd_scratch_check(a):
    check_partition()
    check_image()
    if os.path.realpath(SCRATCH_MNT) != SCRATCH_MNT:
        raise SystemExit("refusing: scratch mountpoint is a symlink")
    os.makedirs(SCRATCH_MNT, exist_ok=True)
    if mount_at(SCRATCH_MNT) is None:
        check_no_loops()
        must("mount", "-o", "loop", SCRATCH_IMG, SCRATCH_MNT)
    check_mount()
    res = {}
    for name, args in (("umount", ("umount", SCRATCH_MNT)),
                       ("e2fsck_fn", ("e2fsck", "-fn", SCRATCH_IMG)),
                       ("mount2", ("mount", "-o", "loop", SCRATCH_IMG, SCRATCH_MNT))):
        r = command(*args)
        res[name] = {"rc": r.returncode, "out": (r.stdout + r.stderr)[-1500:]}
        if r.returncode:
            print(json.dumps(res, indent=1))
            raise SystemExit(1)
        if name == "umount" and mount_at(SCRATCH_MNT) is not None:
            raise SystemExit("refusing: scratch still mounted after umount")
        if name == "umount":
            check_no_loops()
    check_mount()
    print(json.dumps(res, indent=1))


def main():
    ap = argparse.ArgumentParser()
    sp = ap.add_subparsers(dest="cmd", required=True)
    p = sp.add_parser("arm"); p.add_argument("arm", choices=ARMS)
    sp.add_parser("scratch-setup"); sp.add_parser("scratch-check")
    for name in ("write", "verify"):
        p = sp.add_parser(name); p.add_argument("--tag", required=True, type=valid_tag)
    a = ap.parse_args()
    {"arm": cmd_arm, "write": cmd_write, "verify": cmd_verify, "scratch-setup": cmd_scratch_setup,
     "scratch-check": cmd_scratch_check}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
