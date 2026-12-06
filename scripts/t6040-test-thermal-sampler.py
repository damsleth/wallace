#!/usr/bin/env python3
"""Exercise the thermal sampler against temporary sysfs/proc fixtures, never a rig."""
import importlib.util
import os
import shutil
import signal
import sys as python_sys
import subprocess
import tempfile
import time
from pathlib import Path

SCRIPT = Path(__file__).with_name("t6040-thermal-sampler.sh").resolve()
DIES = (["CPU Die Max"] + [f"E-cluster Tex{i}" for i in range(4)]
        + [f"P-cluster Tpx{i}" for i in "01234589ABCD"]
        + [f"GPU {i}" for i in ("Tg04", "Tg05", "Tg0S", "Tg0Y", "Tg0k", "Tg0z", "Tg1V", "Tg1l")])


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        sys, proc = root / "sys", root / "proc"
        h = sys / "class/hwmon/hwmon0"
        h.mkdir(parents=True)
        (h / "name").write_text("macsmc_hwmon\n")
        files = {}
        for i, label in enumerate(DIES + ["Battery 1", "Battery 2", "Battery Hotspot"]):
            (h / f"temp{i}_label").write_text(label + "\n")
            files[label] = h / f"temp{i}_input"
            files[label].write_text("30000\n")
        for path in (sys / "kernel/warn_count", sys / "kernel/oops_count", proc / "sys/kernel/tainted"):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("0\n")
        bin_dir = root / "bin"
        bin_dir.mkdir()
        timeout = shutil.which("timeout") or shutil.which("gtimeout")
        assert timeout, "coreutils timeout or gtimeout required"
        (bin_dir / "timeout").symlink_to(timeout)
        env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ["PATH"])
        out = root / "out"

        def start(seconds=1, spin=0, gpu=()):
            out.unlink(missing_ok=True)
            return subprocess.Popen(
                ["bash", "-c", 'source "$1"; script=$1; shift; thermal_main "$@"',
                 "fixture", str(SCRIPT), str(sys), str(proc), str(seconds), str(out), str(spin), *gpu],
                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

        def result(p, rc, message):
            stdout, stderr = p.communicate(timeout=20)
            assert p.returncode == rc, (p.returncode, stdout, stderr)
            text = out.read_text()
            assert message in stdout or message in text, (stdout, stderr, text)
            for line in text.splitlines():
                if line.startswith("LOAD pids="):
                    for pid in line.split("=", 1)[1].split():
                        try:
                            os.kill(int(pid), 0)
                        except ProcessLookupError:
                            continue
                        raise AssertionError(f"child {pid} survived sampler")
            return text

        def reset():
            for path in files.values():
                path.write_text("30000\n")

        def loaded():
            p = start(seconds=10, spin=1)
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if out.exists() and "LOAD pids=" in out.read_text():
                    return p
                assert p.poll() is None, p.communicate()
                time.sleep(0.02)
            p.kill()
            raise AssertionError("load did not start")

        files["CPU Die Max"].write_text("99999\n")
        result(start(), 0, "RESULT OK")
        for label, value, reason in [("CPU Die Max", "100000", "die 100000"),
                                     ("GPU Tg0Y", "100001", "die 100001"),
                                     ("GPU Tg04", "100000", "die 100000"),
                                     ("Battery 2", "45000", "battery 45000"),
                                     ("Battery 1", "garbage", "battery sensor unreadable"),
                                     ("GPU Tg1l", "", "die sensor unreadable")]:
            reset()
            files[label].write_text(value + "\n")
            text = result(start(spin=1), 3, reason)
            assert "LOAD pids=" not in text, label
        reset()
        files["Battery 2"].unlink()
        result(start(spin=1), 3, "battery sensor unreadable")
        reset()
        (h / "temp0_label").unlink()
        result(start(spin=1), 2, "missing die sensor CPU Die Max")
        (h / "temp0_label").write_text("CPU Die Max\n")
        zone = sys / "class/thermal/thermal_zone0"
        zone.mkdir(parents=True)
        (zone / "type").write_text("gpu0-thermal\n")
        (zone / "temp").write_text("100000\n")
        result(start(spin=1), 3, "die zone gpu0-thermal 100000")
        (zone / "temp").write_text("30000\n")
        for label, new_value, reason in [("CPU Die Max", "100000\n", "die 100000"),
                                          ("Battery 1", "45000\n", "battery 45000"),
                                          ("GPU Tg05", None, "die sensor unreadable")]:
            reset()
            p = loaded()
            if new_value is None:
                files[label].unlink()
            else:
                files[label].write_text(new_value)
            result(p, 3, reason)
        reset()
        p = loaded()
        p.send_signal(signal.SIGTERM)
        result(p, 3, "interrupted")
        reset()
        p = loaded()
        (sys / "kernel/warn_count").write_text("1\n")
        result(p, 3, "new kernel WARN")
        (sys / "kernel/warn_count").write_text("0\n")
        cooling = sys / "class/thermal/cooling_device0"
        cooling.mkdir(parents=True)
        (cooling / "type").write_text("pmc-dcs\n")
        (cooling / "cur_state").write_text("0\n")
        p = loaded()
        (cooling / "cur_state").write_text("1\n")
        result(p, 3, "cooling device pmc-dcs changed state")
        (cooling / "cur_state").write_text("0\n")
        reset()
        gpu_pid = root / "gpu-pid"
        p = start(10, 1, ("--", "bash", "-c", f'echo $$ > "{gpu_pid}"; exec sleep 30'))
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and not gpu_pid.exists():
            assert p.poll() is None, p.communicate()
            time.sleep(0.02)
        assert gpu_pid.exists(), "GPU fixture did not start"
        files["GPU Tg0Y"].write_text("100000\n")
        result(p, 3, "die 100000")
        try:
            os.kill(int(gpu_pid.read_text()), 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError("GPU workload survived thermal stop")
        reset()
        result(start(10, 1, ("--", "bash", "-c", "exit 0")), -signal.SIGKILL, "load process stopped")
        reset()
        gpu_pid.unlink()
        p = start(10, 1, ("--", "bash", "-c", f'echo $$ > "{gpu_pid}"; exec sleep 30'))
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and not gpu_pid.exists():
            assert p.poll() is None, p.communicate()
            time.sleep(0.02)
        assert gpu_pid.exists(), "GPU fixture did not start"
        p.kill()
        p.communicate(timeout=10)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                os.kill(int(gpu_pid.read_text()), 0)
            except ProcessLookupError:
                break
            time.sleep(0.05)
        else:
            raise AssertionError("GPU workload survived sampler loss")
        reset()
        gpu_pid.unlink()
        p = start(20, 1, ("--", "bash", "-c", f'echo $$ > "{gpu_pid}"; exec sleep 30'))
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and (not gpu_pid.exists() or not out.exists() or 'LOAD pids=' not in out.read_text()):
            assert p.poll() is None, p.communicate()
            time.sleep(0.02)
        assert gpu_pid.exists() and 'LOAD pids=' in out.read_text()
        p.send_signal(signal.SIGSTOP)
        files["GPU Tg04"].write_text("100000\n")
        result(p, -signal.SIGKILL, "safety sample stale")
        try:
            os.kill(int(gpu_pid.read_text()), 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError("GPU survived stale monitoring")
        reset()
        gpu_pid.unlink()
        # Parent exits but leaves a child in the original GPU process group.
        command = f'sleep 30 & echo $! > "{gpu_pid}"; sleep 0.3'
        p = start(20, 1, ("--", "bash", "-c", command))
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and not gpu_pid.exists():
            assert p.poll() is None, p.communicate()
            time.sleep(0.02)
        assert gpu_pid.exists()
        result(p, -signal.SIGKILL, "load process stopped")
        try:
            os.kill(int(gpu_pid.read_text()), 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError("GPU descendant survived foreground exit")
        reset()
        gpu_pid.unlink()
        p = start(20, 1, ("--", "bash", "-c", f'echo $$ > "{gpu_pid}"; exec sleep 30'))
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and (not gpu_pid.exists() or not out.exists() or 'LOAD pids=' not in out.read_text()):
            assert p.poll() is None, p.communicate()
            time.sleep(0.02)
        assert gpu_pid.exists()
        group_leader = next(line.rsplit(' ', 1)[-1] for line in out.read_text().splitlines() if line.startswith('LOAD pids='))
        workload = int(gpu_pid.read_text())
        os.kill(int(group_leader), signal.SIGKILL)
        try:
            result(p, -signal.SIGKILL, 'load process stopped')
            try:
                os.kill(workload, 0)
            except ProcessLookupError:
                pass
            else:
                raise AssertionError('GPU workload survived its group supervisor')
        finally:
            try:
                os.kill(workload, signal.SIGKILL)
            except ProcessLookupError:
                pass
        reset()
        gpu_pid.unlink()
        p = start(20, 1, ("--", "bash", "-c", f'echo $$ > "{gpu_pid}"; exec sleep 30'))
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and (not gpu_pid.exists() or not out.exists() or 'LOAD pids=' not in out.read_text()):
            assert p.poll() is None, p.communicate()
            time.sleep(0.02)
        assert gpu_pid.exists() and 'LOAD pids=' in out.read_text()
        watchdog_line = next(line for line in out.read_text().splitlines() if line.startswith('WATCHDOG pid='))
        os.kill(int(watchdog_line.split('=')[1]), signal.SIGSTOP)
        result(p, 3, 'thermal watchdog unavailable')
        try:
            os.kill(int(gpu_pid.read_text()), 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError('GPU survived watchdog freeze')
        reset()
        gpu_pid.unlink()
        p = start(20, 1, ("--", "bash", "-c", f'echo $$ > "{gpu_pid}"; exec sleep 30'))
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and (not gpu_pid.exists() or not out.exists() or 'LOAD pids=' not in out.read_text()):
            assert p.poll() is None, p.communicate()
            time.sleep(0.02)
        assert gpu_pid.exists() and 'LOAD pids=' in out.read_text()
        watchdog_line = next(line for line in out.read_text().splitlines() if line.startswith('WATCHDOG pid='))
        os.kill(int(watchdog_line.split('=')[1]), signal.SIGKILL)
        result(p, 3, 'thermal watchdog unavailable')
        try:
            os.kill(int(gpu_pid.read_text()), 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError('GPU survived watchdog loss')
        reset()
        python_sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location('watchdog', SCRIPT.with_name('t6040-thermal-watchdog.py'))
        watchdog_module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(watchdog_module)
        fake_freshness = root / 'fresh'
        fake_freshness.write_text(str(time.monotonic()))
        marker = root / 'must-not-start'
        orphan = subprocess.Popen([shutil.which('python3'), '-c', watchdog_module.GPU, str(fake_freshness), '5',
                                   '0', 'bash', '-c', f'touch "{marker}"'], start_new_session=True)
        assert orphan.wait(timeout=5) == -signal.SIGKILL and not marker.exists(), 'orphan GPU started'
        orphan = subprocess.run([shutil.which('python3'), '-c', watchdog_module.CPU, str(fake_freshness), '5', '0'], timeout=5)
        assert orphan.returncode == 0, 'orphan spinner did not exit'
        fake_cat = bin_dir / 'cat'
        fake_cat.write_text('#!/bin/bash\ncase "$1" in */temp*_input) sleep 0.3;; esac\nexec /bin/cat "$@"\n')
        fake_cat.chmod(0o755)
        text = result(start(10, 1), -signal.SIGKILL, 'safety sample stale')
        assert 'LOAD pids=' not in text, 'load started without a timely complete sample'
        fake_cat.unlink()
        files["CPU Die Max"].unlink()
        os.mkfifo(files["CPU Die Max"])
        result(start(spin=1), 3, "die sensor unreadable")
        print("thermal sampler fixtures: PASS (thresholds, missing/malformed sensors, mid-load stops, cleanup)")


if __name__ == "__main__":
    main()
