#!/usr/bin/env python3
"""Offline-only: test with the two original graphs, not audio devices.

Usage: test-j614-offline-graph.py J314_GRAPH J700_GRAPH
"""
import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path


here = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("offline_graph", here / "j614-offline-graph.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
assert len(sys.argv) == 3, __doc__
cmd = [sys.executable, str(here / "j614-offline-graph.py"), *sys.argv[1:]]
result = json.loads(subprocess.check_output(cmd))
assert list(result) == ["filter.graph"]  # No PipeWire target or auto-connect properties.
g = result["filter.graph"]
assert g["outputs"] == [f"test_final_{i}:out_{side}" for i in range(3) for side in ("l", "r")]
assert g["links"][-6:] == [
    {"output": source, "input": f"test_final_{i}:in_{side}"}
    for i, pair in enumerate((("copyLW:Out", "copyRW:Out"), ("copyLW2:Out", "copyRW2:Out"), ("convLT:Out", "convRT:Out")))
    for side, source in zip(("l", "r"), pair)
]
original = module.load(sys.argv[1], module.SOURCES[0])["filter.graph"]
assert g["links"][:-6] == original["links"]
assert g["inputs"] == original["inputs"]
for node in g["nodes"][-3:]:
    assert node["plugin"] == "http://lsp-plug.in/plugins/lv2/limiter_stereo"
    assert node["control"] == module.load(sys.argv[2], module.SOURCES[1])["filter.graph"]["nodes"][-2]["control"]
with tempfile.TemporaryDirectory() as d:
    changed = Path(d) / "modified.json"
    changed.write_bytes(Path(sys.argv[1]).read_bytes() + b" ")
    p = subprocess.run([sys.executable, str(here / "j614-offline-graph.py"), str(changed), sys.argv[2]], capture_output=True)
    assert p.returncode != 0 and not p.stdout
print("PASS: detached six-channel J614 ordering, limiter paths and source hash refusal")
