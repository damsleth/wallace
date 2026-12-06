#!/usr/bin/env python3
"""Offline 7001 P3 fixtures and replay of the recorded 2023 cycle 2."""
import copy
from pathlib import Path
import runpy
import unittest

HERE = Path(__file__).resolve().parent
api = runpy.run_path(str(HERE / 't6040-r7-frozen.py'))


class Frozen(unittest.TestCase):
    def setUp(self):
        self.before = {'CLK': (10, 20), 'SUS': {'success': '0', 'fail': '0'},
                       'BAT': {'ac': '0', 'status': 'Discharging', 'volt': '12000000', 'baac': '1000000', 'energy': '40000000'},
                       'R7': {'kernel': 'test', 'boot_id': 'same', 'capacity': '75', 'charge_full': '5000000', 'energy_full': '60000000', 'temp': '300'}}
        self.after = copy.deepcopy(self.before)
        self.after['CLK'] = (10, 3620)
        self.after['SUS']['success'] = '1'
        self.after['BAT'].update(baac='820000', energy='39400000')

    def result(self, unit='mC'):
        return api['p3'](self.before, self.after, unit, 3.66)

    def test_limit_with_both_counter_units(self):
        self.assertAlmostEqual(self.result()[-1], 1.0)
        self.after['BAT']['baac'] = '950000'
        self.assertAlmostEqual(self.result('uAh')[-1], 1.0)
        self.after['BAT']['baac'] = '949999'
        self.assertGreater(self.result('uAh')[-1], 1.0)

    def test_stopped_counter_uses_energy(self):
        self.after['BAT']['baac'] = self.before['BAT']['baac']
        result = self.result()
        self.assertEqual(result[-2], 'energy_now')
        self.assertAlmostEqual(result[-1], 1.0)

    def test_refuse_invalid_evidence(self):
        for group, key, value in [('R7','boot_id','different'), ('R7','temp','450'), ('R7','charge_full','0'),
                                  ('SUS','success','2'), ('SUS','fail','1'), ('BAT','ac','1'), ('BAT','baac','350000')]:
            with self.subTest(key=key):
                old = self.after[group][key]
                self.after[group][key] = value
                with self.assertRaises(ValueError):
                    self.result()
                self.after[group][key] = old

    def test_recorded_w4_watts_and_short_window(self):
        fixture = HERE.parent / 'evidence/logs/2023-w4-cpuidle-20261109'
        a, b = [api['snapshot'](fixture / f'c2-{side}-snap.txt') for side in ('before', 'after')]
        frozen, awake, watts, _, _ = api['measured'](a, b, 'mC', 3.66)
        self.assertAlmostEqual(frozen, 398.86, delta=0.1)
        self.assertAlmostEqual(awake, 8.82, delta=0.01)
        self.assertAlmostEqual(watts, 3.26, delta=0.01)
        with self.assertRaisesRegex(ValueError, '3600'):
            api['p3'](a, b, 'mC', 3.66)


if __name__ == '__main__':
    unittest.main()
