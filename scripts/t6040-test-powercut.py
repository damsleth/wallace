#!/usr/bin/env python3
"""Offline powercut safety and verdict fixtures; no devices, mounts, fsck or network."""
import argparse
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import struct
from types import SimpleNamespace
import unittest
from unittest.mock import patch


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


dev = load("powercut_device", "t6040-powercut-device.py")
host = load("powercut_host", "t6040-powercut-m1.py")


def result(stdout="", rc=0, stderr=""):
    return SimpleNamespace(stdout=stdout, stderr=stderr, returncode=rc)


class DeviceFixtures(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()

    def test_partition_must_match_source_gpt_and_filesystem(self):
        identity = {"PART_ENTRY_TYPE": dev.PART_TYPE, "PART_ENTRY_UUID": dev.PART_UUID,
                    "TYPE": "exfat", "LABEL": "linux"}
        with patch.object(dev, "mount_at", return_value=[dev.PART, "exfat"]), \
             patch.object(dev, "blkid", side_effect=lambda _, key: identity[key]):
            dev.check_partition()
            for key in identity:
                old = identity[key]
                identity[key] = "wrong"
                with self.assertRaises(SystemExit):
                    dev.check_partition()
                identity[key] = old
        for source in ("/dev/nvme0n1p4", "/dev/sda1"):
            with patch.object(dev, "mount_at", return_value=[source, "exfat"]), self.assertRaises(SystemExit):
                dev.check_partition()

    def test_image_and_loop_identity(self):
        image = self.root / "powercut.img"
        image.write_bytes(b"fixture")
        other = self.root / "other.img"
        other.write_bytes(b"fixture")
        link = self.root / "link.img"
        link.symlink_to(image)
        mount = self.root / "mount"
        mount.mkdir()
        identities = {"TYPE": "ext4", "LABEL": "wl-powercut"}
        loop = {"name": "/dev/loop7", "back-file": str(image), "offset": 0, "sizelimit": 0}
        associated = [{"name": "/dev/loop7"}]
        def must(*args):
            if args[0] == "findmnt":
                return "/mnt/linux"
            return json.dumps({"loopdevices": associated if "--associated" in args else [loop]})
        with patch.object(dev, "SCRATCH_IMG", str(image)), patch.object(dev, "SCRATCH_MNT", str(mount)), \
             patch.object(dev, "IMAGE_SIZE", 7), patch.object(dev, "must", side_effect=must), \
             patch.object(dev, "blkid", side_effect=lambda _, key: identities[key]), \
             patch.object(dev, "mount_at", return_value=["/dev/loop7", "ext4"]):
            dev.check_image()
            dev.check_mount()
            associated.append({"name": "/dev/loop8"})
            with self.assertRaises(SystemExit):
                dev.check_mount()
            associated.pop()
            for key, wrong in (("back-file", str(other)), ("offset", 4096), ("sizelimit", 4096), ("name", "/dev/loop8")):
                old = loop[key]
                loop[key] = wrong
                with self.assertRaises(SystemExit):
                    dev.check_mount()
                loop[key] = old
            identities["LABEL"] = "wallace-root"
            with self.assertRaises(SystemExit):
                dev.check_image()
            with patch.object(dev, "SCRATCH_IMG", str(link)), self.assertRaises(SystemExit):
                dev.check_image()
            with patch.object(dev, "mount_at", return_value=["/dev/nvme0n1p3", "ext4"]), self.assertRaises(SystemExit):
                dev.check_mount()

    def test_tags_fresh_directories_and_symlinks(self):
        with patch.object(dev, "SCRATCH_MNT", str(self.root)), patch.object(dev, "check_scratch"):
            for tag in ("../escape", ".", "a/b", "x;reboot", "a" * 65, ""):
                with self.assertRaises(argparse.ArgumentTypeError):
                    dev.run_dir(tag, fresh=True)
                with self.assertRaises(argparse.ArgumentTypeError):
                    host.valid_tag(tag)
            self.assertEqual(dev.run_dir("wb0-1", fresh=True), str(self.root / "wb0-1"))
            with self.assertRaises(FileExistsError):
                dev.run_dir("wb0-1", fresh=True)
            (self.root / "link").symlink_to(self.root / "wb0-1", target_is_directory=True)
            with self.assertRaises(SystemExit):
                dev.run_dir("link")

    def test_writer_refuses_short_write_and_reused_directory(self):
        with patch.object(dev, "SCRATCH_MNT", str(self.root)), patch.object(dev, "check_scratch"), \
             patch.object(dev.os, "write", return_value=1), contextlib.redirect_stdout(io.StringIO()) as output:
            with self.assertRaisesRegex(OSError, "short record write"):
                dev.cmd_write(SimpleNamespace(tag="run"))
            self.assertNotIn("ACK", output.getvalue())
            with self.assertRaises(FileExistsError):
                dev.cmd_write(SimpleNamespace(tag="run"))

    def test_verifier_reads_real_fixture_and_detects_corruption(self):
        run = self.root / "run"
        (run / "meta").mkdir(parents=True)
        (run / "bulk").mkdir()
        (run / "log.bin").write_bytes(dev.record(0) + b"partial")
        (run / "meta" / "m-000000000000").write_bytes(struct.pack("<Q", 0) * 64)
        (run / "bulk" / "b-0").write_bytes(struct.pack("<Q", 0) * (1 << 17))
        with patch.object(dev, "SCRATCH_MNT", str(self.root)), patch.object(dev, "check_scratch"), \
             patch.object(dev.subprocess, "run", return_value=result("EXT4-fs: mounted\n")), \
             contextlib.redirect_stdout(io.StringIO()) as output:
            dev.cmd_verify(SimpleNamespace(tag="run"))
        v = json.loads(output.getvalue())
        self.assertEqual((v["last_contiguous_valid"], v["tail_partial_bytes"], v["meta_bad"]), (0, 7, []))
        self.assertTrue(v["bulk"]["b-0"]["uniform"])
        (run / "log.bin").write_bytes(b"x" * dev.REC)
        (run / "meta" / "m-000000000000").write_bytes(b"bad")
        with patch.object(dev, "SCRATCH_MNT", str(self.root)), patch.object(dev, "check_scratch"), \
             patch.object(dev.subprocess, "run", return_value=result()), \
             contextlib.redirect_stdout(io.StringIO()) as output:
            dev.cmd_verify(SimpleNamespace(tag="run"))
        v = json.loads(output.getvalue())
        self.assertEqual((v["last_contiguous_valid"], v["bad_count"], v["meta_bad"]),
                         (-1, 1, ["m-000000000000"]))
        (run / "log.bin").unlink()
        (run / "log.bin").symlink_to(self.root / "outside")
        with patch.object(dev, "SCRATCH_MNT", str(self.root)), patch.object(dev, "check_scratch"), \
             self.assertRaises(OSError):
            dev.cmd_verify(SimpleNamespace(tag="run"))

    def test_other_loop_attachments_and_missing_image_mount_are_rejected(self):
        for output in ('{"loopdevices": [{"name": "/dev/loop9"}]}', "not json", "{}", '{"loopdevices": null}'):
            with patch.object(dev, "must", return_value=output), self.assertRaises(SystemExit):
                dev.check_no_loops()
        with patch.object(dev, "must", return_value='{"loopdevices": []}'):
            dev.check_no_loops()
        image = self.root / "missing.img"
        with patch.object(dev, "SCRATCH_IMG", str(image)), patch.object(dev, "SCRATCH_MNT", str(self.root)), \
             patch.object(dev, "check_partition"), patch.object(dev, "mount_at", return_value=["/dev/loop9", "ext4"]), \
             self.assertRaises(SystemExit):
            dev.cmd_scratch_setup(None)
        self.assertFalse(image.exists())

    def test_scratch_check_stops_at_each_failed_stage(self):
        for failed in (None, "umount", "e2fsck", "mount"):
            with self.subTest(failed=failed):
                calls = []
                def command(*args):
                    calls.append(args[0])
                    return result(rc=1 if args[0] == failed else 0)
                with patch.object(dev, "SCRATCH_MNT", str(self.root)), \
                     patch.object(dev, "check_partition"), patch.object(dev, "check_image"), \
                     patch.object(dev, "check_mount"), patch.object(dev, "check_no_loops"), \
                     patch.object(dev, "mount_at", side_effect=[["/dev/loop1", "ext4"], None]), \
                     patch.object(dev, "command", side_effect=command), contextlib.redirect_stdout(io.StringIO()):
                    if failed:
                        with self.assertRaises(SystemExit):
                            dev.cmd_scratch_check(None)
                    else:
                        dev.cmd_scratch_check(None)
                expected = ["umount", "e2fsck", "mount"]
                self.assertEqual(calls, expected if failed is None else expected[:expected.index(failed) + 1])

    def test_initial_mount_failure_never_runs_fsck(self):
        with patch.object(dev, "SCRATCH_MNT", str(self.root)), patch.object(dev, "check_partition"), \
             patch.object(dev, "check_image"), patch.object(dev, "check_no_loops"), \
             patch.object(dev, "mount_at", return_value=None), \
             patch.object(dev, "command", return_value=result(rc=1)) as cmd, self.assertRaises(SystemExit):
            dev.cmd_scratch_check(None)
        self.assertEqual([x.args[0] for x in cmd.call_args_list], ["mount"])

    def test_unmount_must_really_unmount(self):
        with patch.object(dev, "SCRATCH_MNT", str(self.root)), patch.object(dev, "check_partition"), \
             patch.object(dev, "check_image"), patch.object(dev, "check_mount"), \
             patch.object(dev, "mount_at", return_value=["/dev/loop1", "ext4"]), \
             patch.object(dev, "command", return_value=result()) as cmd, self.assertRaises(SystemExit):
            dev.cmd_scratch_check(None)
        self.assertEqual([x.args[0] for x in cmd.call_args_list], ["umount"])


class VerdictFixtures(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.out = Path(self.tmp.name)
        self.a = SimpleNamespace(out=self.out, tag="wb0-1", host="unused")
        start = {"start_seq": 0, "write_cache": "write back", "flush_interval": "0", "uname": "fixture"}
        self.lines = ["# arm=wb0 tag=wb0-1 started 2026-01-01T00:00:00", "1 START " + json.dumps(start)]
        for seq in range(17):
            self.lines.append(f"1 ACK {seq}")
            if seq % 16 == 0:
                self.lines.append(f"1 META {seq}")
            if seq % 64 == 0:
                self.lines.append(f"1 BULK {seq}")
        self.fsck = {k: {"rc": 0, "out": ""} for k in ("umount", "e2fsck_fn", "mount2")}
        self.verify = {"records_in_file": 17, "last_contiguous_valid": 16, "bad_count": 0,
                       "bad_records": [], "tail_partial_bytes": 0, "meta_max_seq": 16,
                       "meta_files": ["m-000000000000", "m-000000000016"], "meta_bad": [],
                       "bulk": {"b-0": {"seq": 0, "size": 1 << 20, "uniform": True}}, "dmesg_fs": []}

    def verdict(self, fsck=None, rc=0, verify=None):
        (self.out / "powercut-wb0-1.acks").write_text("\n".join(self.lines) + "\n")
        responses = [result(json.dumps(self.fsck if fsck is None else fsck), rc),
                     result(json.dumps(self.verify if verify is None else verify))]
        with patch.object(host.subprocess, "run", side_effect=responses) as remote, \
             contextlib.redirect_stdout(io.StringIO()):
            code = host.check(self.a)
        verdict = json.loads((self.out / "powercut-wb0-1.verdict.json").read_text())
        return code, verdict, remote.call_count

    def test_clean_fixture(self):
        code, v, calls = self.verdict()
        self.assertEqual((code, v["PASS"], calls), (0, True, 2))

    def test_empty_incomplete_and_arm_mismatch_cannot_pass(self):
        for lines in ([], self.lines[:2], self.lines[:3], self.lines[:4],
                      [self.lines[0].replace("wb0", "wt", 1), *self.lines[1:]],
                      [self.lines[0], self.lines[1], "1 ACK 1"]):
            with self.subTest(lines=lines):
                self.lines, old = lines, self.lines
                code, v, calls = self.verdict()
                self.lines = old
                self.assertEqual((code, v["PASS"], calls), (1, False, 0))

    def test_missing_and_failed_fsck_stages(self):
        for fsck, rc in (({}, 0), (self.fsck, 255),
                         ({**self.fsck, "e2fsck_fn": {"rc": 4}}, 0),
                         ({**self.fsck, "umount": {"rc": 1}}, 0),
                         ({**self.fsck, "mount2": {"rc": 1}}, 0)):
            with self.subTest(fsck=fsck, rc=rc):
                code, v, calls = self.verdict(fsck=fsck, rc=rc)
                self.assertEqual((code, v["PASS"], calls), (1, False, 1))

    def test_every_acknowledged_metadata_and_bulk_must_survive(self):
        for altered in ({**self.verify, "meta_files": ["m-000000000016"]},
                        {**self.verify, "bulk": {}},
                        {**self.verify, "last_contiguous_valid": 15},
                        {**self.verify, "dmesg_fs": ["EXT4-fs error: journal aborted"]}):
            with self.subTest(altered=altered):
                code, v, _ = self.verdict(verify=altered)
                self.assertEqual((code, v["PASS"]), (1, False))

    def test_old_metadata_can_be_removed_by_unreceived_durable_write(self):
        altered = {**self.verify, "records_in_file": 513, "last_contiguous_valid": 512,
                   "meta_files": ["m-000000000016"]}
        code, v, _ = self.verdict(verify=altered)
        self.assertEqual((code, v["PASS"]), (0, True))

    def test_incomplete_verifier_report_fails(self):
        for key in ("records_in_file", "tail_partial_bytes", "meta_files", "dmesg_fs"):
            report = dict(self.verify)
            del report[key]
            code, v, _ = self.verdict(verify=report)
            self.assertEqual((code, v["PASS"]), (1, False))


if __name__ == "__main__":
    unittest.main()
