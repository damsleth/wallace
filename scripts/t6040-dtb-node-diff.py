#!/usr/bin/env python3
"""Node-level diff of two DTBs, phandles normalised to node paths (host-only, read-only).

Usage: t6040-dtb-node-diff.py OLD.dtb NEW.dtb [--image Image]

Prints, per node whose effective status or properties differ: the node path, its compatible, old/new
effective status (status resolved through ancestors), each differing property, and, with --image,
whether each compatible string occurs in the kernel Image (a driver match table can bind it).
A property whose only change is a renumbered phandle is reported as "phandle-renumber".
Needs dtc on PATH. Host-only: opens no device, writes nothing.
"""
import re
import subprocess
import sys


def parse(dtb):
    src = subprocess.run(["dtc", "-q", "-I", "dtb", "-O", "dts", "-s", dtb],
                         check=True, capture_output=True, text=True).stdout
    nodes, stack = {}, []
    for raw in src.splitlines():
        line = raw.strip()
        if not line or line.startswith("/dts-v1/") or line.startswith("/memreserve/"):
            continue
        m = re.match(r"^(?:[\w-]+:\s*)?([^\s{]+)\s*\{$", line)
        if m:
            name = m.group(1)
            path = "/" if name == "/" else stack[-1].rstrip("/") + "/" + name
            stack.append(path)
            nodes.setdefault(path, {})
            continue
        if line == "};":
            stack.pop()
            continue
        m = re.match(r"^([^=\s;]+)\s*(?:=\s*(.*))?;$", line)
        if m and stack:
            nodes[stack[-1]][m.group(1)] = m.group(2) if m.group(2) is not None else "<true>"
    phandles = {}
    for path, props in nodes.items():
        if "phandle" in props:
            phandles[props["phandle"].strip("<>").strip()] = path
    return nodes, phandles


def norm(value, phandles):
    return re.sub(r"0x[0-9a-f]+", lambda m: "&" + phandles[m.group(0)] if m.group(0) in phandles else m.group(0), value)


def status(nodes, path):
    p = path
    while True:
        st = nodes.get(p, {}).get("status")
        if st is not None and st.strip('"') not in ("okay", "ok"):
            return st.strip('"')
        if p == "/":
            return "okay"
        p = p.rsplit("/", 1)[0] or "/"


def main():
    args = sys.argv[1:]
    image = None
    if "--image" in args:
        i = args.index("--image")
        image = args[i + 1]
        del args[i:i + 2]
    (a, pa), (b, pb) = parse(args[0]), parse(args[1])
    blob = open(image, "rb").read() if image else b""
    for path in sorted(set(a) | set(b)):
        na, nb = a.get(path), b.get(path)
        sa = status(a, path) if na is not None else "absent"
        sb = status(b, path) if nb is not None else "absent"
        diffs = []
        for k in sorted(set(na or {}) | set(nb or {})):
            if k == "phandle":
                continue
            va, vb = (na or {}).get(k), (nb or {}).get(k)
            if va == vb:
                continue
            if va is not None and vb is not None and norm(va, pa) == norm(vb, pb):
                diffs.append(f"  {k}: phandle-renumber")
            else:
                diffs.append(f"  {k}: {va!s:.100} -> {vb!s:.100}")
        if not diffs and sa == sb:
            continue
        compat = (nb if nb is not None else na).get("compatible", "")
        bind = ""
        if image and compat:
            bind = " bind-candidates=" + (",".join(
                c for c in re.findall(r'"([^"]+)"', compat) if c.encode() + b"\0" in blob) or "none")
        print(f"{path}  status {sa} -> {sb}  compatible={compat}{bind}")
        for d in diffs:
            print(d)


if __name__ == "__main__":
    main()
