#!/usr/bin/env python3
"""Does a BUILT kernel open the J614s speakers' volume through the protection's lease only? Runs its own limit function in an emulator.

  uv run --with unicorn python3 scripts/wallace-speaker-cap-check.py <Image> <System.map>

It finds the settings the driver uses for this Mac, calls macaudio_vlimit_unlock() with every state of lock and interface,
and reads the maximum it gives snd_soc_limit_volume() for the six amplifiers. The control counts half decibels, 201 is
0 dB and 1 is -100 dB. Exit 0 only if the maximum is 0 dB, Aurora's level, on the lease interface and -100 dB on every other and when locked.
It is a maximum: the J614s is on the lease interface from the start, and reads 201 at rest too. That nothing plays until a lease is
granted (volumes at 0, starts refused) is other code of the driver, which this does not run.
The offsets are those of struct macaudio_snd_data in patches/linux-wallace-beta3.3. Another layout fails here; it does not pass.
A running kernel is checked by wallace-audio itself, at every start of the protection.
"""
import struct
import sys

from unicorn import UC_ARCH_ARM64, UC_HOOK_CODE, UC_MODE_ARM, Uc
from unicorn.arm64_const import (UC_ARM64_REG_LR, UC_ARM64_REG_PC, UC_ARM64_REG_SP, UC_ARM64_REG_W1, UC_ARM64_REG_W2,
                                 UC_ARM64_REG_X0, UC_CPU_ARM64_MAX)

CAP, FLOOR, LEASE = 201, 1, 1  # LEASE: enum macaudio_spk_iface
CARD, CFG, VOLS, NR_VOLS, IFACE = 0x38, 0x330, 0x478, 0x488, 0x4BC
MA, STACK, END = 0x10000000, 0x20000000, 0x30000000


def limits(image, symbols, unlock, iface):
    """The maximum that the function sets, one per volume control."""
    text, start = symbols["_text"], symbols["macaudio_vlimit_unlock"]
    names = {a: n for n, a in symbols.items()}
    u = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
    u.ctl_set_cpu_model(UC_CPU_ARM64_MAX)
    u.mem_map(text, (len(image) + 0x1FFFFF) & ~0xFFFF)
    u.mem_write(text, image)
    for area in (MA, STACK, END):
        u.mem_map(area, 0x20000)
    for offset, form, value in ((CARD, "<Q", MA + 0x8000), (CFG, "<Q", symbols["macaudio_j614_cfg"]), (IFACE, "<I", iface),
                                (NR_VOLS, "<I", 6), (VOLS, "<Q", MA + 0x9000),
                                *((0x9000 + 8 * i, "<Q", MA + 0xA000 + 0x100 * i) for i in range(6))):
        u.mem_write(MA + offset, struct.pack(form, value))
    got = []

    def call(uc, address, _size, _data):
        name = names.get(address)
        if name and address != start:  # every other kernel function: note it, return 0
            if name == "snd_soc_limit_volume":
                got.append(uc.reg_read(UC_ARM64_REG_W2))
            uc.reg_write(UC_ARM64_REG_X0, 0)
            uc.reg_write(UC_ARM64_REG_PC, uc.reg_read(UC_ARM64_REG_LR))

    u.hook_add(UC_HOOK_CODE, call)
    for reg, value in ((UC_ARM64_REG_SP, STACK + 0x10000), (UC_ARM64_REG_LR, END), (UC_ARM64_REG_X0, MA), (UC_ARM64_REG_W1, unlock)):
        u.reg_write(reg, value)
    u.emu_start(start, END, count=5000)
    return got


def main(image_path, map_path):
    with open(image_path, "rb") as f:
        image = f.read()
    symbols = {}
    with open(map_path) as f:
        for line in f:
            address, _, name = line.split()
            symbols.setdefault(name, int(address, 16))
    at, used = -1, set()  # struct of_device_id: compatible[128], then the settings
    while (at := image.find(b"apple,j614-macaudio\0", at + 1)) >= 0:
        used.add(struct.unpack_from("<Q", image, at + 128)[0])
    bad = [] if symbols["macaudio_j614_cfg"] in used else ["the driver does not use macaudio_j614_cfg for this Mac"]
    for unlock in (0, 1):
        for iface in (0, 1, 2):
            want = CAP if unlock and iface == LEASE else FLOOR
            got = limits(image, symbols, unlock, iface)
            print(f"unlock {unlock}, interface {iface}: maximum {got} (0.5 dB steps, 201 = 0 dB)")
            if got != [want] * 6:
                bad.append(f"unlock {unlock}, interface {iface}: wanted six times {want}")
    for b in bad:
        print("FAIL ", b)
    print("speaker cap:", "FAIL" if bad else "OK, 0 dB through the lease interface only")
    return bool(bad)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(*sys.argv[1:]))
