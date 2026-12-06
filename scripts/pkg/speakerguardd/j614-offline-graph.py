#!/usr/bin/env python3
"""Generate an unconnected J614 stand-in graph for offline inspection only.

Usage: j614-offline-graph.py J314_GRAPH J700_GRAPH > /tmp/j614-graph.json
Inputs: Asahi asahi-audio ab1b469 J314 graph and Aurora asahi-audio 61d8ec80
J700 graph. Output is derived from their authors' work, modified 2026-12-01.
The J314 graph/FIRs match Asahi's v4.2 (MIT) byte-for-byte; the Aurora
archive is also MIT. Copyright (c) 2022 The Asahi Linux Contributors.
Keep the source archives and their licence files with any distributed output.
This is not a PipeWire configuration and has no target, sink, install or enable path.
It is not J614 tuning or speaker protection; never connect it to hardware.
"""
import copy
import hashlib
import json
import re
import sys
from pathlib import Path


SOURCES = (
    "f8e7a9b83686ff122d0347579ae28f3fb5c931c44c9b27d12aaceed8150cf0f9",
    "51089beba6cfed435c248e606ead8207ba8e702f59e3f4d8eb7d54f84e2e6479",
)


def load(path, expected):
    data = Path(path).read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"unexpected source digest: {path}")
    # These pinned PipeWire SPA-JSON files contain trailing commas.
    return json.loads(re.sub(r",\s*([}\]])", r"\1", data.decode()))


def graph(j314, j700):
    g = copy.deepcopy(j314["filter.graph"])
    old = g["outputs"]
    expected = ["copyLW:Out", "copyRW:Out", "convLT:Out", "convRT:Out", "copyLW2:Out", "copyRW2:Out"]
    if old != expected:
        raise ValueError("unexpected J314 output order")
    limiter = next(n for n in j700["filter.graph"]["nodes"] if n["name"] == "final_lim")
    if limiter["plugin"] != "http://lsp-plug.in/plugins/lv2/limiter_stereo":
        raise ValueError("unexpected limiter")
    # J614's physical slots are LW1, RW1, LW2, RW2, LT, RT. The J700
    # limiter settings are solely a test fixture, not a hardware ceiling.
    outputs = [old[i] for i in (0, 1, 4, 5, 2, 3)]
    g["outputs"] = []
    for i in range(3):
        node = copy.deepcopy(limiter)
        node["name"] = f"test_final_{i}"
        g["nodes"].append(node)
        for side, source in zip(("l", "r"), outputs[2 * i:2 * i + 2]):
            g["links"].append({"output": source, "input": f"{node['name']}:in_{side}"})
            g["outputs"].append(f"{node['name']}:out_{side}")
    return {"filter.graph": g}


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    source = [load(path, digest) for path, digest in zip(sys.argv[1:], SOURCES)]
    json.dump(graph(*source), sys.stdout, indent=2)
    print()


if __name__ == "__main__":
    main()
