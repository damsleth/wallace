#!/usr/bin/env python3
# Read-only: NVMe Get Log Page, SMART / Health Information (LID 0x02), from the
# controller through NVME_IOCTL_ADMIN_CMD. It writes nothing to the device.
# Used for goal-7000 H3 (unsafe-shutdown budget); see
# evidence/2026-11-09-t6040-h3-unsafe-shutdown-method.md.
# No nvme-cli or smartmontools is needed. Prints key=value lines.
# Usage (root): t6040-nvme-smart.py [/dev/nvme0]
import ctypes, fcntl, os, sys

class NvmeAdminCmd(ctypes.Structure):  # struct nvme_admin_cmd (uapi/linux/nvme_ioctl.h)
    _fields_ = [("opcode", ctypes.c_uint8), ("flags", ctypes.c_uint8),
                ("rsvd1", ctypes.c_uint16), ("nsid", ctypes.c_uint32),
                ("cdw2", ctypes.c_uint32), ("cdw3", ctypes.c_uint32),
                ("metadata", ctypes.c_uint64), ("addr", ctypes.c_uint64),
                ("metadata_len", ctypes.c_uint32), ("data_len", ctypes.c_uint32),
                ("cdw10", ctypes.c_uint32), ("cdw11", ctypes.c_uint32),
                ("cdw12", ctypes.c_uint32), ("cdw13", ctypes.c_uint32),
                ("cdw14", ctypes.c_uint32), ("cdw15", ctypes.c_uint32),
                ("timeout_ms", ctypes.c_uint32), ("result", ctypes.c_uint32)]

assert ctypes.sizeof(NvmeAdminCmd) == 72
NVME_IOCTL_ADMIN_CMD = 0xC0484E41  # _IOWR('N', 0x41, struct nvme_admin_cmd)
GET_LOG_PAGE, LID_SMART, LEN = 0x02, 0x02, 512

dev = sys.argv[1] if len(sys.argv) > 1 else "/dev/nvme0"
buf = ctypes.create_string_buffer(LEN)
cmd = NvmeAdminCmd(opcode=GET_LOG_PAGE, nsid=0xFFFFFFFF,
                   addr=ctypes.addressof(buf), data_len=LEN,
                   cdw10=((LEN // 4 - 1) << 16) | LID_SMART, timeout_ms=5000)
fd = os.open(dev, os.O_RDONLY)
try:
    rc = fcntl.ioctl(fd, NVME_IOCTL_ADMIN_CMD, cmd)
except OSError as e:  # the kernel refused before the controller saw it (EPERM, ENOTTY, ENODEV, EINTR)
    print(f"device={dev}\nstatus=kernel errno={e.errno} {e.strerror}")
    sys.exit(2)
finally:
    os.close(fd)
# rc is the NVMe completion status (SCT in bits 10:8, SC in bits 7:0); 0 = success.
print(f"device={dev}\nstatus={rc:#x} sct={(rc >> 8) & 7:#x} sc={rc & 0xff:#x}")
if rc != 0:
    sys.exit(1)  # an NVMe status: the controller refused the log page

raw = buf.raw
u128 = lambda off: int.from_bytes(raw[off:off + 16], "little")
print(f"critical_warning={raw[0]:#x}")
print(f"temperature_c={int.from_bytes(raw[1:3], 'little') - 273}")
print(f"available_spare_pct={raw[3]}\npercentage_used={raw[5]}")
for name, off in (("data_units_read", 32), ("data_units_written", 48),
                  ("power_cycles", 112), ("power_on_hours", 128),
                  ("unsafe_shutdowns", 144), ("media_errors", 160),
                  ("num_err_log_entries", 176)):
    print(f"{name}={u128(off)}")
