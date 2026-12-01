#!/usr/bin/env python3
"""Replay the REAL HW3 sensor-check recordings (adult tester, 2026-11-26) through
the exact in-app live pipeline: 100 Hz rows -> 1 Hz -> baseline -> windows -> score.

The recordings are 1-4 minutes long, shorter than the 300 s baseline the app needs,
so this check uses a REDUCED 60 s baseline (min 20/40/40 valid seconds) only to see
whether the real stream produces scorable windows at all. Not an accuracy test."""
import csv, json, sys
from collections import Counter
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import live_features as lf
ROOT = Path(__file__).resolve().parents[2]
m = json.loads((ROOT / 'assets/models/live_population_isolation_forest.json').read_text())
scorer = lambda f: lf.score_trees(m['trees'], m['max_samples'], f)

def num(x, f=float):
    return None if x in ('', None) else f(float(x))

report = {'note': __doc__.strip(), 'files': {}}
lf.BASELINE_SECONDS, lf.MIN_BASE_HR, lf.MIN_BASE_EDA, lf.MIN_BASE_ACC = 60, 20, 40, 40
lf.STAB_MIN_S = lf.STAB_MAX_S = 1   # short bench logs: skip the settling wait
for name in ['hr1', 'hr2', 'motion', 'gsr']:
    ag = lf.Aggregator(); sec = []
    for r in csv.DictReader(open(ROOT / f'data/hw3_real/hw3_{name}_raw.csv')):
        o = ag.add(int(float(r['t_ms'])), num(r['ibi_ms'], int), num(r['gsr_raw'], int),
                   float(r['ax']), float(r['ay']), float(r['az']))
        if o: o['label'] = r['label']; sec.append(o)
    with open(ROOT / f'data/hw3_real/hw3_{name}_1hz.csv', 'w', newline='') as f:
        w = csv.writer(f); w.writerow(['t_ms', 'hr_bpm', 'eda_us_hw1_formula', 'gsr_raw_latest', 'acc_rms_g', 'label'])
        for o in sec:
            w.writerow([o['t_ms'], o['hr'] and round(o['hr'], 2), o['eda'] and round(o['eda'], 3), o['gsr_raw'], o['acc'] and round(o['acc'], 4), o['label']])
    p = lf.LivePipeline(scorer, m['threshold']); events = []
    for o in sec:
        e = p.add(o)
        if e: events.append(e)
    wins = [e for e in events if e['event'] == 'window']
    report['files'][name] = {
        'seconds_1hz': len(sec),
        'valid_seconds': {'hr': sum(o['hr'] is not None for o in sec),
                          'eda_contact': sum(lf.eda_ok(o['eda']) for o in sec),
                          'eda_saturated': sum(o['eda'] is not None and o['eda'] >= lf.GSR_SATURATED_US for o in sec),
                          'acc': sum(o['acc'] is not None for o in sec)},
        'baseline': next((e['status'] for e in events if e['event'] == 'baseline'), 'recording_too_short'),
        'window_status': dict(Counter(e['status'] for e in wins)),
        'scores': [round(e['score'], 4) for e in wins if 'score' in e]}
(ROOT / 'data/hw3_real/hw3_live_pipeline_replay.json').write_text(json.dumps(report, indent=2, ensure_ascii=False))
print(json.dumps(report['files'], indent=1, ensure_ascii=False))
