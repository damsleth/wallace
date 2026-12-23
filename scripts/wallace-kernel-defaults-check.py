#!/usr/bin/env python3
"""Is a BUILT device tree and kernel config what the image needs? The tree is Aurora's for this Mac with everything on.

  wallace-kernel-defaults-check.py <board.dtb> <.config> ['<kernel command line>']
  wallace-kernel-defaults-check.py --self-test <good board.dtb> <good .config>

Exit 0 only if everything holds. --self-test breaks each rule once and expects a failure each time.
Host only, needs dtc. It does not see what the loader changes in the tree at boot.
"""
import re
import subprocess
import sys
from pathlib import Path

PMGR = "/power-management@502800000/power-controller@"
OFF = {  # node: why
    "/sleep-controller@502888000": "Aurora's deep sleep, which reset the Mac",
    PMGR + "350": "ps_dispext0_cpu, off in Aurora's tree too",
    PMGR + "4a0": "ps_dispext1_cpu, off in Aurora's tree too",
}
ON = {  # node: what
    "/sound": "speakers", "/mailbox@406608000": "Secure Enclave",
    "/spi@429108000/fingerprint@0": "Touch ID", "/spmi@509014000/pmic@e/rtc": "wake alarm", "/avd@280000000": "video decoder",
    "/spmi@509188000/usb-pd@c": "left USB-C port", "/spmi@509188000/usb-pd@a": "left USB-C port", "/spmi@509198000/usb-pd@c": "right USB-C port",
}
THERE = {  # node: a property it needs
    "/sep@406600000": "aurora,sep-handoff-version",  # aura turns the node on at boot, only with this
    PMGR + "348": "apple,sleep-wakeup-path",  # the display processors run through our sleep
}
CONFIG = {  # option: value
    "APPLE_PMP_THERMAL": "n",  # it would write voltages
    "TYPEC_TPS6598X_DEBUG_COMMANDS": "n",  # USB-PD controller commands from debugfs
    "APPLE_SEP": "m",  # user space loads it, after the owner has set Touch ID up
    "BRCMFMAC": "m",  # built in, it asks for the Mac's firmware before that is there, once
    "APPLE_SIO": "y", "DRM_APPLE_AUDIO": "y", "DRM_APPLE_DCP_T6030_AUDIO": "y",  # HDMI sound: all three
}
# drm/asahi is the module "aurora" since beta3.1. nohibernate: outside the Secure Enclave exception.
CMDLINE = ["aurora.g15_plus_support=1", "drm_aurora.g15_plus_support=0", "nohibernate"]


def load(dtb):
    """{path: {property: raw text, or None for an empty one}}"""
    src = subprocess.run(["dtc", "-q", "-I", "dtb", "-O", "dts", str(dtb)], check=True, capture_output=True, text=True).stdout
    stack, nodes = [], {}
    for line in map(str.strip, src.splitlines()):
        if line.endswith("{"):
            stack.append(line[:-1].split(":")[-1].strip().strip("/"))
            nodes["/".join(stack) or "/"] = {}
        elif line == "};":
            stack.pop()
        elif stack and line.endswith(";"):
            key, _, value = line[:-1].partition(" = ")
            nodes["/".join(stack) or "/"][key] = value or None
    return nodes


def on(nodes, path):
    parts = path.split("/")
    ups = ("/".join(parts[:i]) for i in range(2, len(parts) + 1))
    return all(nodes[p].get("status", '"okay"') in ('"okay"', '"ok"') for p in ups)


def kconfig(path):
    text = Path(path).read_text()
    assert "CONFIG_ARM64=y" in text, f"{path} is not an arm64 kernel config"
    return dict(re.findall(r"^CONFIG_(\w+)=(.*)$", text, re.M))


def check(nodes, config, cmdline=None):
    bad = [f"no node {p}: this list is out of date" for p in {*OFF, *ON, *THERE} if p not in nodes]
    bad += [f"{p} is on ({why})" for p, why in OFF.items() if p in nodes and on(nodes, p)]
    bad += [f"{p} is off ({what})" for p, what in ON.items() if p in nodes and not on(nodes, p)]
    bad += [f"{p} lacks {k}" for p, k in THERE.items() if p in nodes and k not in nodes[p]]
    bad += [f"CONFIG_{o}={config.get(o, 'n')}, not {v}" for o, v in CONFIG.items() if config.get(o, "n") != v]
    return bad + [f"command line lacks {a}" for a in CMDLINE if cmdline is not None and a not in cmdline.split()]


def self_test(dtb, cfg):
    nodes, config, full = load(dtb), kconfig(cfg), " ".join(CMDLINE)
    assert check(nodes, config, full) == [], check(nodes, config, full)
    tests = [(f"{p} is on", {**nodes, p: {**nodes[p], "status": '"okay"'}}, config, full) for p in OFF]
    tests += [(f"{p} is off", {**nodes, p: {**nodes[p], "status": '"disabled"'}}, config, full) for p in ON]
    tests += [(f"{p} lacks {k}", {**nodes, p: {a: b for a, b in nodes[p].items() if a != k}}, config, full) for p, k in THERE.items()]
    tests += [(f"CONFIG_{o}=", nodes, {**config, o: "y" if v != "y" else "m"}, full) for o, v in CONFIG.items()]
    tests += [(f"lacks {a}", nodes, config, full.replace(a, "")) for a in CMDLINE]
    for want, *args in tests:
        assert any(want in b for b in check(*args)), f"{want}: not noticed"
    print(f"self-test OK: {len(tests)} planted faults noticed")


def main(argv):
    if argv[:1] == ["--self-test"] and len(argv) == 3:
        return self_test(*argv[1:])
    if len(argv) not in (2, 3) or argv[0].startswith("-"):
        sys.exit(__doc__)
    bad = check(load(argv[0]), kconfig(argv[1]), *argv[2:])
    for b in bad:
        print("FAIL ", b)
    print(f"defaults: {'FAIL' if bad else 'OK'} (command line {'checked' if len(argv) == 3 else 'NOT checked'})")
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
