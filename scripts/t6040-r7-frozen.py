#!/usr/bin/env python3
"""7001 P3: analyze two `t6040-s2idle-cycle.sh r7-snap` files, offline.

Supply the pinned kernel's counter unit and measured awake idle watts on battery.
No rig access. The numerical result cannot establish fixture or thermal compliance.
"""
import argparse
import math
from pathlib import Path


def snapshot(path):
    rows = {}
    for line in path.read_text().splitlines():
        fields = line.split()
        if fields and fields[0] in ('CLK', 'BAT', 'SUS', 'R7'):
            key, *values = fields
            if key in rows:
                raise ValueError(f'{path}: duplicate {key}')
            rows[key] = tuple(map(float, values)) if key == 'CLK' else dict(v.split('=', 1) for v in values)
    return rows


def measured(before, after, unit, awake_w):
    (ma, ba), (mb, bb) = before['CLK'], after['CLK']
    awake, elapsed = mb - ma, bb - ba
    frozen = elapsed - awake
    if not all(map(math.isfinite, (frozen, awake, awake_w))) or awake < 0 or frozen <= 0 or awake_w <= 0:
        raise ValueError('invalid clocks or awake reference power')
    a, b = before['BAT'], after['BAT']
    if any(s['ac'] != '0' or s['status'] != 'Discharging' or int(s['volt']) <= 0 for s in (a, b)):
        raise ValueError('both snapshots require positive voltage on battery')
    first, last = before['SUS'], after['SUS']
    if int(last['success']) != int(first['success']) + 1 or last['fail'] != first['fail']:
        raise ValueError('expected exactly one successful suspend and no failed suspend')
    volts = (int(a['volt']) + int(b['volt'])) / 2e6
    dq = (int(a['baac']) - int(b['baac'])) / (3.6 if unit == 'mC' else 1)
    gauge_wh = (int(a['energy']) - int(b['energy'])) / 1e6
    source = 'charge_counter'
    wh = dq * volts / 1e6
    if dq == 0 and gauge_wh > 0:
        wh, source = gauge_wh, 'energy_now'
    elif dq < 0 or gauge_wh < 0 or abs(wh - gauge_wh) > 0.024 + 0.20 * wh:
        # Nominal-voltage gauge, ~11 mWh steps; reject a gross unit/counter mismatch.
        raise ValueError('counters disagree; inspect units and gauge before using this window')
    wh -= awake * awake_w / 3600
    if wh <= 0:
        raise ValueError('no measurable discharge after awake correction')
    return frozen, awake, wh * 3600 / frozen, volts, source


def p3(before, after, unit, awake_w):
    frozen, awake, watts, volts, source = measured(before, after, unit, awake_w)
    if frozen < 3600:
        raise ValueError(f'{frozen:.1f} seconds frozen; P3 needs at least 3600')
    a, b = before['R7'], after['R7']
    if not a['boot_id'] or a['boot_id'] != b['boot_id'] or not a['kernel'] or a['kernel'] != b['kernel']:
        raise ValueError('snapshots must be from the same boot and kernel')
    if not 40 <= int(a['capacity']) <= 80 or not 0 <= int(b['capacity']) <= int(a['capacity']):
        raise ValueError('invalid state-of-charge band')
    if max(int(a['temp']), int(b['temp'])) >= 450:
        raise ValueError('battery reached 45 C')
    key = 'energy_full' if source == 'energy_now' else 'charge_full'
    if int(a[key]) <= 0 or int(a[key]) != int(b[key]):
        raise ValueError(f'invalid or changed {key}')
    full_wh = int(a[key]) / 1e6 * (1 if source == 'energy_now' else volts)
    return frozen, awake, watts, source, 100 * watts / full_wh


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('before', type=Path)
    ap.add_argument('after', type=Path)
    ap.add_argument('--counter-unit', required=True, choices=('mC', 'uAh'))
    ap.add_argument('--awake-w', required=True, type=float)
    args = ap.parse_args()
    try:
        frozen, awake, watts, source, rate = p3(snapshot(args.before), snapshot(args.after), args.counter_unit, args.awake_w)
    except (OSError, KeyError, ValueError) as e:
        ap.exit(2, f'invalid P3 evidence: {e}\n')
    print(f'frozen {frozen:.1f} s, awake {awake:.1f} s, {source}: {watts:.3f} W, {rate:.3f} %/h')
    print(f'P3 numerical criterion (<= 1 %/h): {"met" if rate <= 1 else "missed"}')
    return int(rate > 1)


if __name__ == '__main__':
    raise SystemExit(main())
