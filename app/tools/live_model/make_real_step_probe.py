#!/usr/bin/env python3
"""v0.8.1: add a REAL-data parity probe (device-monitor-261129-173149.log,
session 1: baseline OK, then a still-hand GSR step 20 -> 45-50 uS that never
comes back) to assets/models/live_parity_probe_cases.json, so `flutter test`
checks that the Dart pipeline handles the step exactly like the Python reference
(hold -> EDA_STEP_CONFIRMED -> re-anchor, no 'check' window).

Re-run after tools/live_model/train_live_model.py (which rewrites the probe file)."""
import json, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import live_features as lf
from replay_device_log import rows
ROOT = Path(__file__).resolve().parents[2]
LOG = ROOT / 'data/hw3_real/device-monitor-261129-173149.log'
SRC = 'REAL_device-monitor-261129-173149_session1_step'
START_S, END_S = 282.4, 1090.0   # baseline button -> just before the sensor was removed

m = json.loads((ROOT / 'assets/models/live_population_isolation_forest.json').read_text())
scorer = lambda f: lf.score_trees(m['trees'], m['max_samples'], f)
ag = lf.Aggregator(); sec = []; t0 = None
for t, ibi, g, ax, ay, az, ev in rows(LOG):
    t0 = t if t0 is None else t0
    o = ag.add(t, ibi, g, ax, ay, az)
    if o and START_S <= (o['t_ms'] - t0) / 1000.0 < END_S:
        sec.append(o)
p = lf.LivePipeline(scorer, m['threshold']); exp = []; log = []
for o in sec:
    e = p.add({'hr': o['hr'], 'eda': o['eda'], 'acc': o['acc']})
    log += [k for k, _ in p.pop_log()]
    if e and e['event'] == 'window':
        exp.append({'status': e['status'], 'level': e['level'], 'score': e.get('score'),
                    'features': e['features']})
assert p.base is not None and 'EDA_STEP_CONFIRMED' in log, log
assert not any(w['level'] == 'check' for w in exp), 'step must not alert'
probe = {'source': SRC, 'readings': [[o['hr'], o['eda'], o['acc']] for o in sec],
         'baseline': p.base, 'stab_seconds': p.stab_s, 'stab_timeout': p.stab_timeout,
         'expected': exp, 'log_kinds': log}
path = ROOT / 'assets/models/live_parity_probe_cases.json'
probes = [q for q in json.loads(path.read_text()) if q['source'] != SRC] + [probe]
path.write_text(json.dumps(probes, separators=(',', ':')))
from collections import Counter
print(SRC, len(sec), 's,', dict(Counter(w['status'] for w in exp)), dict(Counter(w['level'] for w in exp)), log)
