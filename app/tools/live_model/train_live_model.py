#!/usr/bin/env python3
"""Train the LIVE population Isolation Forest on wholly synthetic windows and
export it for Dart (assets/models/live_population_isolation_forest.json).

Features are RELATIVE to each wearer's own 5-minute baseline, so the same model
can be applied to a new wearer after the in-app baseline, without retraining.
Output is a novelty score, NOT a behaviour/emotion probability.
"""
from __future__ import annotations
import csv, gzip, json, math, sys
from collections import defaultdict
from pathlib import Path
import numpy as np
from sklearn.ensemble import IsolationForest
from joblib import dump
sys.path.insert(0, str(Path(__file__).resolve().parent))
import live_features as lf

ROOT = Path(__file__).resolve().parents[2]
D = ROOT / 'data/live_synthetic'
N_TREES, MAX_SAMPLES, Q = 100, 256, 0.99

def load():
    rows = []
    with gzip.open(D / 'live_windows_SYNTHETIC.csv.gz', 'rt') as f:
        for r in csv.DictReader(f):
            rows.append(r)
    return rows

def vec(r):
    return [float(r[k]) for k in lf.FEATURES]

def export_trees(model):
    trees = []
    for est in model.estimators_:
        t = est.tree_
        trees.append([[int(t.feature[i]), float(t.threshold[i]), int(t.children_left[i]),
                       int(t.children_right[i]), int(t.n_node_samples[i])] for i in range(t.node_count)])
    return trees

def evaluate(rows, scores, threshold, events):
    """Replay the persistence/activity rule per child-day on window sequences."""
    by = defaultdict(list)
    for r, s in zip(rows, scores):
        by[(r['split'], r['child'], int(r['day']))].append((r, s))
    res = {'checks_normal_days': 0, 'hours_normal_days': 0.0, 'checks_scripted_days_outside_events': 0,
           'pre_escalation': {'episodes': 0, 'detected': 0, 'latency_s': []},
           'excited_play': {'episodes': 0, 'with_check': 0}, 'artifact_checks': 0,
           'windows': defaultdict(int)}
    ev = defaultdict(list)
    for e in events:
        ev[(e['split'], e['child'], e['day'])].append(e)
    for key, seq in by.items():
        split = key[0]
        if split == 'train':
            continue
        streak = 0; checks = []; last = -10**9
        for r, s in seq:
            res['windows'][r['status']] += 1
            if r['status'] != 'ok':
                streak = 0; continue
            novel = s > threshold
            streak = streak + 1 if novel else 0
            active = float(r['acc_mean_g']) > lf.ACTIVE_ACC_G
            t = int(r['t_end_s'])
            if novel and streak >= lf.PERSIST_WINDOWS and not active and t - last >= 300:
                checks.append(t); last = t
        if split == 'test_normal':
            res['checks_normal_days'] += len(checks); res['hours_normal_days'] += 6.0
            continue
        used = set()
        for e in ev[key]:
            lo, hi = e['start_s'], e['start_s'] + e['dur_s'] + 90
            hit = [c for c in checks if lo <= c <= hi]
            used.update(hit)
            if e['kind'] == 'pre_escalation':
                res['pre_escalation']['episodes'] += 1
                if hit:
                    res['pre_escalation']['detected'] += 1
                    res['pre_escalation']['latency_s'].append(min(hit) - lo)
            elif e['kind'] == 'excited_play':
                res['excited_play']['episodes'] += 1
                res['excited_play']['with_check'] += bool(hit)
            else:
                res['artifact_checks'] += len(hit)
        res['checks_scripted_days_outside_events'] += len([c for c in checks if c not in used])
    lat = res['pre_escalation'].pop('latency_s')
    res['pre_escalation']['median_latency_s'] = float(np.median(lat)) if lat else None
    res['false_checks_per_hour_normal_days'] = res['checks_normal_days'] / max(res['hours_normal_days'], 1)
    res['windows'] = dict(res['windows'])
    return res

def main():
    rows = load()
    meta = json.loads((D / 'live_synthetic_metadata.json').read_text())
    ok = [r for r in rows if r['status'] == 'ok']
    train = [r for r in ok if r['split'] == 'train']
    X = np.array([vec(r) for r in train])
    model = IsolationForest(n_estimators=N_TREES, max_samples=MAX_SAMPLES, contamination='auto',
                            random_state=20261127, n_jobs=-1).fit(X)
    tr_scores = -model.score_samples(X)
    trees = export_trees(model)
    for i in range(0, len(X), max(1, len(X) // 25)):
        assert abs(lf.score_trees(trees, MAX_SAMPLES, X[i].tolist()) - tr_scores[i]) < 1e-10
    test_rows = [r for r in rows if r['split'] != 'train']
    sc = np.zeros(len(test_rows))
    idx = [i for i, r in enumerate(test_rows) if r['status'] == 'ok']
    sc[idx] = -model.score_samples(np.array([vec(test_rows[i]) for i in idx]))
    report = {'version': '0.7.1', 'dataset': 'WHOLLY SYNTHETIC fictional children; sensor noise modelled on HW3 adult test',
              'interpretation': 'unsupervised novelty vs wearer baseline; NOT behaviour prediction',
              'features': lf.FEATURES, 'train_windows': len(train),
              'train_children': len({r['child'] for r in train}),
              'baseline_status': {}, 'threshold_quantile': Q, 'by_quantile': {}}
    for b in meta['baselines']:
        report['baseline_status'][b['status']] = report['baseline_status'].get(b['status'], 0) + 1
    for q in (0.98, 0.99, 0.995):
        th = float(np.quantile(tr_scores, q))
        report['by_quantile'][str(q)] = {'threshold': th, **evaluate(test_rows, sc, th, meta['events'])}
    threshold = float(np.quantile(tr_scores, Q))
    bundle = {'format_version': 2, 'algorithm': 'IsolationForest', 'kind': 'live_population',
              'training_data': 'SYNTHETIC_ONLY', 'interpretation': 'signal_novelty_not_behavior',
              'input': 'ble_1hz_relative_to_wearer_baseline', 'features': lf.FEATURES,
              'gsr_formula': 'hw1_grove_v0.3_unverified',
              'pipeline': {'baseline_seconds': lf.BASELINE_SECONDS, 'min_baseline': [lf.MIN_BASE_HR, lf.MIN_BASE_EDA, lf.MIN_BASE_ACC],
                           'window': lf.WINDOW, 'hop': lf.HOP, 'min_window': [lf.MIN_WIN_HR, lf.MIN_WIN_EDA, lf.MIN_WIN_ACC],
                           'hr_std_floor': lf.HR_STD_FLOOR, 'eda_contact_min_us': lf.GSR_CONTACT_MIN_US,
                           'eda_saturated_us': lf.GSR_SATURATED_US, 'active_acc_g': lf.ACTIVE_ACC_G,
                           'persist_windows': lf.PERSIST_WINDOWS,
                           'stab_min_s': lf.STAB_MIN_S, 'stab_max_s': lf.STAB_MAX_S, 'stab_span': lf.STAB_SPAN,
                           'stab_min_contact': lf.STAB_MIN_CONTACT, 'stab_max_drift': lf.STAB_MAX_DRIFT,
                           'base_max_trend': lf.BASE_MAX_TREND, 'spike_ref_n': lf.SPIKE_REF_N,
                           'spike_ratio': lf.SPIKE_RATIO, 'spike_max_run': lf.SPIKE_MAX_RUN,
                           'win_max_artifact': lf.WIN_MAX_ARTIFACT, 'hr_motion_hold_g': lf.HR_MOTION_HOLD_G,
                           'step_confirm_s': lf.STEP_CONFIRM_S, 'base_max_artifact': lf.BASE_MAX_ARTIFACT,
                           'off_reset_s': lf.OFF_RESET_S},
              'max_samples': MAX_SAMPLES, 'threshold': threshold, 'threshold_quantile': Q,
              'train_windows': len(train), 'trees': trees}
    (ROOT / 'assets/models/live_population_isolation_forest.json').write_text(
        json.dumps(bundle, separators=(',', ':'), allow_nan=False))
    dump({'model': model, 'features': lf.FEATURES, 'threshold': threshold}, ROOT / 'data/live_model_SYNTHETIC.joblib')
    # ---- parity probes: full 1 Hz sequences through the whole pipeline
    probes = []
    scorer = lambda f: lf.score_trees(trees, MAX_SAMPLES, f)
    for name in sorted(D.glob('live_1hz_*_SYNTHETIC.csv.gz')):
        with gzip.open(name, 'rt') as f:
            day = list(csv.DictReader(f))
        def rd(r):
            g = lambda k: None if r[k] == '' else float(r[k])
            return {'hr': g('hr_bpm'), 'eda': g('eda_us'), 'acc': g('acc_rms_g'), 'label': int(r['scripted_label'])}
        conv = [rd(r) for r in day]
        start = next((i for i, r in enumerate(conv) if r['label']), 4000)
        seq = conv[:1000] + conv[max(1000, start - 300): start + 600]
        p = lf.LivePipeline(scorer, threshold)
        exp = []
        for r in seq:
            e = p.add(r)
            if e and e['event'] == 'window':
                exp.append({'status': e['status'], 'level': e['level'], 'score': e.get('score'),
                            'features': e['features']})
        probes.append({'source': name.name, 'readings': [[r['hr'], r['eda'], r['acc']] for r in seq],
                       'baseline': p.base, 'stab_seconds': p.stab_s, 'stab_timeout': p.stab_timeout,
                       'expected': exp})
    (ROOT / 'assets/models/live_parity_probe_cases.json').write_text(json.dumps(probes, separators=(',', ':')))
    (ROOT / 'data/live_model_report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False))
    print(json.dumps(report, indent=1, ensure_ascii=False))

if __name__ == '__main__':
    main()
