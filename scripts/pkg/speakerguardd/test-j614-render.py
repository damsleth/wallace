#!/usr/bin/env python3
"""Render the detached candidate in a device-free, network-free Linux container.

Usage: test-j614-render.py GENERATED_GRAPH J314_FIR_DIRECTORY
Requires PipeWire, pw-cat, pw-link, Bankstown 1.1.0, LSP LV2 and ffmpeg.
This synthetic experiment does not validate J614 tuning or speaker protection.
"""
import json
import math
import os
import re
import socket
import struct
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path


if len(sys.argv) != 3:
    raise SystemExit(__doc__)
if Path('/dev/snd').exists() or set(socket.if_nameindex()) != {(1, 'lo')}:
    raise SystemExit('Refusing to run: need no audio devices and loopback-only networking')
source = json.loads(Path(sys.argv[1]).read_text())
if list(source) != ['filter.graph']:
    raise SystemExit('Refusing graph with external routing')
g = source['filter.graph']
fir_dir = str(Path(sys.argv[2]).resolve())
for node in g['nodes']:
    if node.get('label') == 'convolver':
        node['config']['filename'] = [str(Path(fir_dir) / Path(p).name) for p in node['config']['filename']]
limiters = g['nodes'][-3:]
assert all(n['plugin'] == 'http://lsp-plug.in/plugins/lv2/limiter_stereo' and n['control']['th'] == 0.944 for n in limiters)
modules = ('libpipewire-module-protocol-native', 'libpipewire-module-metadata',
           'libpipewire-module-spa-node-factory', 'libpipewire-module-client-node',
           'libpipewire-module-adapter', 'libpipewire-module-link-factory', 'libpipewire-module-access')
port_config = {'mode': 'dsp', 'position': 'preserve'}
config = {
    'context.properties': {'core.daemon': True, 'core.name': 'pipewire-0', 'default.clock.rate': 48000},
    'context.spa-libs': {'audio.convert.*': 'audioconvert/libspa-audioconvert',
                         'audio.adapt': 'audioconvert/libspa-audioconvert', 'support.*': 'support/libspa-support'},
    'context.modules': [{'name': n} for n in modules] + [
        {'name': 'libpipewire-module-filter-chain', 'args': {
            'filter.graph': g,
            'capture.props': {'node.name': 'j614-test-in', 'media.class': 'Audio/Sink',
                              'audio.channels': 2, 'audio.position': ['FL', 'FR'], 'adapter.auto-port-config': port_config},
            'playback.props': {'node.name': 'j614-test-out', 'media.class': 'Audio/Source',
                               'audio.channels': 6, 'audio.position': [f'AUX{i}' for i in range(6)],
                               'adapter.auto-port-config': port_config}}}],
    'context.objects': [{'factory': 'spa-node-factory', 'args': {'factory.name': 'support.node.driver',
                        'node.name': 'Dummy-Driver', 'node.group': 'pipewire.dummy', 'priority.driver': 20000}}],
}

with tempfile.TemporaryDirectory() as d:
    root = Path(d)
    env = dict(os.environ, XDG_RUNTIME_DIR=d)
    cfg = root / 'pipewire.conf'
    cfg.write_text(json.dumps(config))
    program = root / 'program.wav'
    with wave.open(str(program), 'wb') as f:
        f.setnchannels(2)
        f.setsampwidth(2)
        f.setframerate(48000)
        for i in range(48000 * 4):
            # Impulses and near-Nyquist tones deliberately stress sample/inter-sample peaks.
            v = 32767 if i % 4096 == 0 else round(32767 * math.sin(2 * math.pi * 11000 * i / 48000 + 0.37))
            f.writeframesraw(struct.pack('<hh', v, -v))
    log = (root / 'pipewire.log').open('w+')
    daemon = subprocess.Popen(['pipewire', '-c', str(cfg)], env=env, stdout=log, stderr=log)
    children = []
    try:
        time.sleep(1)
        if daemon.poll() is not None:
            log.seek(0)
            raise RuntimeError(f'PipeWire exited: {log.read()}')
        playback = subprocess.Popen(['pw-cat', '-p', '--target', '0', '-P', '{ node.name = fixture-player adapter.auto-port-config = { mode = dsp position = preserve } }', str(program)], env=env)
        record = subprocess.Popen(['pw-cat', '-r', '--target', '0', '-P', '{ node.name = fixture-recorder adapter.auto-port-config = { mode = dsp position = preserve } }',
                                   '--rate', '48000', '--channels', '6', '--channel-map', ','.join(f'AUX{i}' for i in range(6)),
                                   '--format', 'f32', '-n', str(48000 * 2), str(root / 'out.wav')], env=env, stderr=subprocess.PIPE, text=True)
        children += [playback, record]
        time.sleep(1)
        outs = subprocess.check_output(['pw-link', '-o'], env=env, text=True, timeout=5).splitlines()
        ins = subprocess.check_output(['pw-link', '-i'], env=env, text=True, timeout=5).splitlines()
        print('outputs:', outs, 'inputs:', ins, flush=True)
        for i in range(6):
            subprocess.run(['pw-link', f'j614-test-out:capture_AUX{i}', f'fixture-recorder:input_AUX{i}'], env=env, check=True, timeout=5)
        for side in ('FL', 'FR'):
            subprocess.run(['pw-link', f'fixture-player:output_{side}', f'j614-test-in:playback_{side}'], env=env, check=True, timeout=5)
        rc = record.wait(timeout=12)
        errors = record.stderr.read()
        print(f'recorder exit={rc}, stderr={errors!r}', flush=True)
        # pw-cat 1.6.12 quits at --sample-count but returns 1 unless drained.
        if rc != 1 or errors:
            raise RuntimeError(f'unexpected recorder exit: {rc}, {errors}')
        probe = json.loads(subprocess.check_output(['ffprobe', '-v', 'error', '-show_entries',
            'stream=codec_name,sample_rate,channels,duration_ts,time_base', '-of', 'json', str(root / 'out.wav')], text=True))['streams']
        if len(probe) != 1 or probe[0] != {'codec_name': 'pcm_f32le', 'sample_rate': '48000', 'channels': 6, 'time_base': '1/48000', 'duration_ts': 96000}:
            raise RuntimeError(f'incomplete or unexpected recording: {probe}')
        assert playback.wait(timeout=12) == 0
        failures = []
        for i in range(6):
            p = subprocess.run(['ffmpeg', '-hide_banner', '-nostats', '-i', str(root / 'out.wav'), '-af',
                                f'pan=mono|c0=c{i},ebur128=peak=true', '-f', 'null', '-'], text=True, capture_output=True, check=True)
            peaks = re.findall(r'Peak:\s*(-?\d+(?:\.\d+)?) dBFS', p.stderr)
            if not peaks:
                raise RuntimeError(f'No true-peak measurement on channel {i}: {p.stderr}')
            peak = float(peaks[-1])
            print(f'AUX{i} true peak: {peak:.1f} dBFS')
            if peak <= -90:
                failures.append(f'Channel {i} silent: not a valid test')
            if peak > 20 * math.log10(0.944) + 0.2:
                failures.append(f'Channel {i} exceeds test-only threshold (allowing 0.2 dB meter rounding)')
        if failures:
            raise RuntimeError('; '.join(failures))
        print('PASS: synthetic true peaks under the borrowed test threshold; NOT speaker protection')
    finally:
        for p in children + [daemon]:
            if p.poll() is None:
                p.terminate()
            try:
                p.wait(timeout=3)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
        log.close()
