"""Replay the sampler with synthetic IORegistry snapshots and a simulated overnight delay."""
import os
import plistlib
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

source = Path(__file__).with_name("t6040-macos-power-sample.sh").read_text()
program = compile(source.split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0], "sampler", "exec")


def row(count, load, ac=False, adapter=0):
    return plistlib.dumps([dict(ExternalConnected=ac, PowerTelemetryData=dict(
        SystemLoadAccumulatorCount=count, AccumulatedSystemLoad=load,
        SystemPowerInAccumulatorCount=adapter, AccumulatedSystemPowerIn=adapter*9000))])


def check(first, last, wanted):
    with TemporaryDirectory() as directory:
        log = Path(directory) / "result"
        with patch.dict(os.environ, WALLACE_POWER_LOG=str(log)), patch.object(sys, "argv", ["-", "90"]), \
                patch.object(subprocess, "check_output", side_effect=[first, last]), \
                patch("time.sleep"), patch("time.time", side_effect=[1000, 29800]):
            try:
                exec(program, {})
            except SystemExit as error:
                assert error.code and not log.exists() and wanted is None, error
            else:
                assert wanted and wanted in log.read_text() and "elapsed 28800.0" in log.read_text()


start = row(1, 2**33)
check(start, row(101, 2**33 + 650000), "6.500 W over 100")
check(row(1, 10, True), row(2, 20, True, 1), "SystemPowerIn: 9.000")
for bad in (start, row(0, 2**34), row(2, 10), row(2, 2**34, True),
            row(2, 2**34, adapter=1), plistlib.dumps([{}]), b"bad"):
    check(start, bad, None)
print("PASS power interval fixtures")
