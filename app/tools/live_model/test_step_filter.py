#!/usr/bin/env python3
"""v0.8.1 checks of the GSR step hold (same scenarios as test/live_novelty_pipeline_test.dart)."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import live_features as lf

def settle_and_baseline(p, n_base=lf.BASELINE_SECONDS):
    for t in range(200):
        p.add({'hr': 70, 'eda': 21.0 + (t % 3) * .05, 'acc': .004})
    for t in range(n_base):
        p.add({'hr': 70 + (t % 5), 'eda': 21.0 + (t % 3) * .05, 'acc': .004})

def run(p, n, eda):
    outs = []
    for t in range(n):
        e = p.add({'hr': 71 + (t % 3), 'eda': eda(t), 'acc': .004})
        if e: outs.append(e)
    return outs

score = lambda f: 1.0 if abs(f[1]) > 0.3 else 0.0   # 'novel' only for a big EDA ratio
# 1) step that never comes back: held, then re-anchored, never 'check'
p = lf.LivePipeline(score, 0.5); settle_and_baseline(p); assert p.base
outs = run(p, 240, lambda t: 44.0 + (t % 3) * .1)
kinds = [k for k, _ in p.pop_log()]
assert 'EDA_STEP_CONFIRMED' in kinds and 'EDA_REANCHOR' in kinds, kinds
assert abs(p.base['eda_mean'] / 21.05 - 44.1 / 21.05) < 0.05, p.base
assert not any(o.get('level') == 'check' for o in outs)
assert any(o['status'] == 'eda_step_hold' for o in outs)
assert outs[-1]['status'] == 'ok' and outs[-1]['level'] == 'normal', outs[-1]
# 2) transient (+60 % for 25 s, then back): EDA_RECOVERED, baseline unchanged
p = lf.LivePipeline(score, 0.5); settle_and_baseline(p); b0 = p.base['eda_mean']
run(p, 60, lambda t: 34.0 if t < 25 else 21.0)
kinds = [k for k, _ in p.pop_log()]
assert 'EDA_RECOVERED' in kinds and 'EDA_STEP_CONFIRMED' not in kinds, kinds
assert p.base['eda_mean'] == b0
# 3) saturation is never accepted
p = lf.LivePipeline(score, 0.5); settle_and_baseline(p)
run(p, 200, lambda t: 49.9)
assert p.rej_run == 200 and 'EDA_SATURATED' in [k for k, _ in p.pop_log()]
# 4) step at the end of the baseline -> baseline FAILS ('eda_step'), not 'ok'
p = lf.LivePipeline(score, 0.5)
t = 0
while p.stabilizing:
    p.add({'hr': 70, 'eda': 21.0 + (t % 3) * .05, 'acc': .004}); t += 1
ev = []
for t in range(lf.BASELINE_SECONDS + 120):
    e = p.add({'hr': 70 + (t % 5), 'eda': (21.0 if t < 280 else 44.0) + (t % 3) * .05, 'acc': .004})
    if e and e['event'] == 'baseline': ev.append(e['status'])
assert p.base is None and ev == ['eda_step'], ev
print('step filter checks PASSED')
