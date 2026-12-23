"""Self-test of wallace-audio: python3 -I test-wallace-audio.py <wallace-audio>. The judges on fixtures, and that a
failure in the middle of arming, a stop signal or a power cut leaves nothing armed, that nothing sounds before the check, that
"off" is said only when they are off, and that a release without speakers says so. Touches no sound hardware."""
import contextlib
import copy
import importlib.machinery
import importlib.util
import io
import json
import os
import signal
import sys
import tempfile

loader = importlib.machinery.SourceFileLoader("wa", sys.argv[1])
wa = importlib.util.module_from_spec(importlib.util.spec_from_loader("wa", loader))
sys.dont_write_bytecode = True
loader.exec_module(wa)
quiet, wa.say = wa.say, lambda m: None


def stops(f, *a):
    try:
        f(*a)
    except wa.Stop:
        return True
    return False


def mixer(vol="0", fault="0,0,0", top=141, amps=6, step="0.50"):
    out = ""
    for i in range(amps):
        out += (f"numid={2 * i + 1},iface=MIXER,name='Amp{i} Speaker Volume'\n  ; type=INTEGER,access=rw---R--,values=1,"
                f"min=0,max={top},step=0\n  : values={vol}\n  | dBscale-min=-100.50dB,step={step}dB,mute=1\n"
                f"numid={2 * i + 2},iface=MIXER,name='Amp{i} Amp Fault Status'\n  ; type=INTEGER,access=r--v----,"
                f"values=3,min=0,max=255,step=0\n  : values={fault}\n")
    return out


# No unit that opens the amplifiers runs before "provision" wrote its file: with a tuning there speakerguardd starts by itself.
units = os.path.join(os.path.dirname(sys.argv[1]), "../lib/systemd/system")
for unit in ("", "-provision", "-selfcheck", "-seat"):
    with open(f"{units}/speakerguardd-v2{unit}.service.d/10-wallace-owner.conf") as f:
        assert f.read().endswith(f"\n[Unit]\nConditionPathExists={wa.CONF}\n"), unit

J = wa.judge_amps
for top, db in ((141, -30), (201, 0)):  # a kernel up to -8, and a later one
    assert J(mixer(top=top), True) == db and J(mixer(vol=str(top), top=top), False) == db
    assert stops(J, mixer(vol=str(top), top=top), True)
for top in (1, 140, 142, 202):
    assert stops(J, mixer(top=top), False), top
assert stops(J, mixer().replace("max=141", "max=201", 1), False)
assert stops(J, mixer(fault="0,1,0"), False)
assert stops(J, mixer(amps=5), False) and stops(J, "", False)
assert stops(J, mixer().replace("dBscale", "dBminmax"), False)

names = [["W_L_1", 125], ["W_L_2", 125], ["W_R_1", 130], ["W_R_2", 125], ["T_L", 140], ["T_R", 138]]


def dump(ch):
    return {"tuning": {"spp3": {"num_channels": len(ch), "channels": [
        {"speaker_name": n, "ol_thermal": {"temperature_limit": t}} for n, t in ch]}}}


assert not stops(wa.judge_limits, dump(names))
for i, n, t in ((0, "W_L_1", 131), (4, "T_L", 141), (1, "W_L_1", 125), (2, "B_R_1", 125), (3, "W_R_2", "125"),
                (3, "W_R_2", True), (3, "W_R_2", None), (3, "W_R_2", float("nan"))):
    bad = copy.deepcopy(names)
    bad[i] = [n, t]
    assert stops(wa.judge_limits, dump(bad)), (n, t)
assert stops(wa.judge_limits, dump([])) and stops(wa.judge_limits, dump(names[:5])) and stops(wa.judge_limits, {})

ident = {"verified": True, "kind": "Installer", "board": "j614s", "unit_bound": True}
assert not stops(wa.judge_identity, ident)
for k in ident:
    assert stops(wa.judge_identity, {**ident, k: None})

rec = {"record": {"result": "pass", "kernel": "K", "reasons": []}}
bind = "result=pass\nkernel=K\n"
assert not stops(wa.judge_record, rec, bind, "K")
assert not stops(wa.judge_record, rec, bind + "volume_cap_cdb=-3000\n", "K")  # made by an older wallace-media
assert stops(wa.judge_record, rec, bind, "L")
assert stops(wa.judge_record, {"record": {**rec["record"], "reasons": ["x"]}}, bind, "K")
assert stops(wa.judge_record, {"record": {"result": "pass", "kernel": "K"}}, bind, "K")

# A release whose device tree has the speakers off: one sentence, and nothing is tried
with tempfile.TemporaryDirectory() as tmp:
    wa.NODE, wa.run = f"{tmp}/status", None
    assert not wa.off_here()
    for text, off in (("okay\0", False), ("disabled\0", True)):
        open(wa.NODE, "w").write(text)
        assert wa.off_here() is off
    assert stops(wa.provision, wa.ADT)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        assert wa.status() == 1
    assert out.getvalue() == f"speakers     off: {wa.NOT_HERE}\n"

# Arming against a fake machine: every step that can fail, one at a time
with tempfile.TemporaryDirectory() as tmp:
    wa.CONF, wa.OFF, wa.STATE, wa.TRIAL = f"{tmp}/etc/provision.conf", f"{tmp}/var/off", tmp, f"{tmp}/run.conf"
    kernel = os.uname().release

    class R:
        def __init__(self, out="", code=0):
            self.stdout, self.stderr, self.returncode = out, "", code

    def machine(broken=None, off=False):
        seen = {"grants": 3, "calls": []}

        def run(*argv, timeout=60, check=False):
            line = " ".join(argv)
            seen["calls"].append(line)
            if "start" in argv and "speakerguardd-v2" in line:  # a power cut empties /run: nothing may be left then
                assert os.path.exists(wa.CONF) and os.path.realpath(wa.CONF) == os.path.realpath(wa.TRIAL), line
            if broken == "sigterm" and "-selfcheck" in line and "start" in argv:
                os.kill(os.getpid(), signal.SIGTERM)
            if "speakerguardd-v2-switchtest.service" in line and "start" in argv:
                seen["grants"] += {"no-grant": 0, "two-grants": 2}.get(broken, 1)
                r = copy.deepcopy(rec)
                r["record"]["kernel"] = kernel
                if broken == "selfcheck":
                    r["record"]["result"] = "fail"
                open(f"{tmp}/selfcheck.json", "w").write(json.dumps(r))
                open(f"{tmp}/selfcheck.bind", "w").write(bind.replace("=K", f"={kernel}"))
            if line == "systemctl start speakerguardd-v2.service" and broken == "idle-grant":
                seen["grants"] += 1
            if argv[0] == "dmesg":
                if broken == "dmesg":
                    raise wa.Stop("dmesg: exit 1") if check else AssertionError("dmesg: its exit code is not looked at")
                return R("Speaker protection granted\n" * seen["grants"])
            if argv[0] == "amixer":
                return R(mixer(vol="141" if broken == "open" else "0"))
            if "Result" in argv:
                return R("exit-code" if broken == "unit" else "success")
            if "is-active" in argv:
                return R(code={"supervisor": 3, "still-on": 0, "no-answer": 1}.get(broken, 3 if off else 0))
            return R()

        wa.run = run
        wa.time.sleep = lambda s: None
        return seen

    os.makedirs(f"{tmp}/etc")
    wa.BUNDLES = [f"{tmp}/fetched", f"{tmp}/installer"]
    assert wa.stored() is None
    for b in reversed(wa.BUNDLES):  # what the installer collected serves too; what provision fetched goes first
        os.mkdir(b)
        assert wa.stored() == b
    m = machine()
    wa.arm("ada")
    os.unlink(wa.TRIAL)
    text = open(wa.CONF).read()
    assert "SGV2_SEAT_USER=ada\n" in text and f"SGV2_BUNDLE={tmp}/fetched\n" in text
    assert not os.path.exists(wa.OFF) and "session-start" in m["calls"][-1]
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    for broken in ("dmesg", "no-answer", "no-grant", "two-grants", "selfcheck", "idle-grant", "open", "unit", "supervisor", "sigterm"):
        m = machine(broken)
        try:
            wa.arm("ada")
            raise AssertionError(f"{broken}: armed")
        except wa.Stop:
            assert broken != "sigterm" and os.path.exists(wa.OFF), broken
            os.unlink(wa.OFF)
        except SystemExit:
            assert broken == "sigterm" and not os.path.exists(wa.OFF)
        assert not os.path.lexists(wa.CONF), broken
        assert "session-start" in m["calls"][-1] and "systemctl stop --no-block speakerguardd-v2.service" in m["calls"]
    # Off: said only when the service has stopped
    for broken, good in ((None, True), ("still-on", False), ("no-answer", False)):
        open(wa.CONF, "w").close()
        m = machine(broken, off=True)
        assert stops(wa.off) is not good and not os.path.lexists(wa.CONF) and os.path.exists(wa.OFF), broken
        assert "systemctl stop speakerguardd-v2.service" in m["calls"]
print("wallace-audio: self-test passed")
