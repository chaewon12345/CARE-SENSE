#!/usr/bin/env python3
"""5-minute-ahead challenging-behaviour PREDICTION DEMO (synthetic labels only).

1. Fictional children / days from tools/live_model (same sensor model as the live app)
   + invented behaviour episodes: precursor_behavior (60 %), sudden_behavior (15 %,
   no warning signs), false_precursor (25 %, looks like a precursor, nothing happens).
2. The exact in-app live pipeline -> 15 s windows -> 10 history features.
3. Label: a behaviour onset within the next 300 s. Windows during / just after a
   behaviour are excluded (that is not *prediction*).
4. GradientBoostingClassifier -> JSON for Dart. Threshold chosen on validation kids
   for <= 0.1 false alerts / hour; reported on unseen test kids.
The model can only rediscover the invented precursor rule. NOT clinical evidence.
"""
from __future__ import annotations
import json, math, pickle, sys
from multiprocessing import Pool
from pathlib import Path
import numpy as np
from sklearn.ensemble import GradientBoostingClassifier
from sklearn.metrics import roc_auc_score
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE)); sys.path.insert(0, str(HERE.parent / 'live_model'))
import live_features as lf
import generate_live_synthetic as g
import predict_features as pf

ROOT = HERE.parents[1]
SEED = 20261128
HORIZON = 300
PERSIST = 2          # consecutive predictions >= threshold
COOLDOWN = 600
TARGET_FA_H = 0.1

def plan_day(rng):
    k = int(np.clip(rng.poisson(2.5), 1, 5))
    slots = sorted(rng.choice(np.arange(g.PRE_S + 900, g.DAY_S - 600, 1800), size=k, replace=False))
    kinds = rng.choice(['precursor_behavior', 'sudden_behavior', 'false_precursor'], size=k, p=[.6, .15, .25])
    return [(str(a), int(s + rng.integers(0, 900))) for a, s in zip(kinds, slots)]

def run_day(job):
    split, cid, day, tr = job
    rng = np.random.default_rng([SEED, int(cid[1:]), day, ord(cid[0])])
    plan = plan_day(rng)
    rows, events = g.simulate_day(rng, tr, False, behavior_plan=plan)
    beh = [e for e in events if e['kind'] in ('precursor_behavior', 'sudden_behavior')]
    p = lf.LivePipeline(scorer=lambda f: 0.0, threshold=1.0); pr = pf.Predictor()
    out = []; gap = 0; seq = []
    for r in rows:
        if r is None:
            gap += 1; continue
        if gap > 10: p.gap(); pr.reset()
        gap = 0
        e = p.add(r)
        if e is None or e['event'] != 'window':
            if e is not None and e['event'] == 'baseline' and p.base is None:
                return split, cid, day, events, [], []
            continue
        x = pr.add(e['status'], e['features'], e['acc_mean'])
        t = r['t']
        seq.append([e['status'], e['features'], e['acc_mean'], t])
        if x is None:
            continue
        if any(b['onset_s'] <= t <= b['onset_s'] + b['dur_s'] + 120 for b in beh):
            continue
        y = int(any(t < b['onset_s'] <= t + HORIZON for b in beh))
        out.append((t, x, y))
    return split, cid, day, events, out, seq

def alerts_for(ts_probs, th):
    """ts_probs: list of (t, prob|None) in order; returns alert times."""
    al = []; streak = 0; last = -10**9
    for t, pv in ts_probs:
        if pv is None:
            streak = 0; continue
        streak = streak + 1 if pv >= th else 0
        if streak >= PERSIST and t - last >= COOLDOWN:
            al.append(t); last = t
    return al

def day_probs(days, clf):
    """attach d['tp'] = [(t, prob|None)] using one batched predict_proba per day."""
    for d in days:
        pr = pf.Predictor(); xs = []; meta = []
        beh = [e for e in d['events'] if e['kind'] != 'false_precursor']
        for status, f, acc, t in d['seq']:
            x = pr.add(status, f, acc)
            during = any(b['onset_s'] <= t <= b['onset_s'] + b['dur_s'] + 120 for b in beh)
            meta.append((t, x is not None and not during))
            if x is not None and not during: xs.append(x)
        p = iter(clf.predict_proba(np.array(xs))[:, 1]) if xs else iter(())
        d['tp'] = [(t, float(next(p)) if ok else None) for t, ok in meta]

def evaluate(days, model, th):
    r = {'hours': 0.0, 'false_alerts': 0, 'precursor_behavior': [0, 0], 'sudden_behavior': [0, 0],
         'false_precursor_alerted': [0, 0], 'lead_s': []}
    for d in days:
        if not d['seq']:
            continue
        r['hours'] += 6.0
        al = alerts_for(d['tp'], th)
        used = set()
        for e in d['events']:
            o = e['onset_s']
            hit = [a for a in al if o - HORIZON <= a < o]
            if e['kind'] == 'false_precursor':
                r['false_precursor_alerted'][1] += 1
                r['false_precursor_alerted'][0] += bool([a for a in al if o - 600 <= a <= o + 120])
                continue
            r[e['kind']][1] += 1
            if hit:
                r[e['kind']][0] += 1; r['lead_s'].append(o - min(hit)); used.update(hit)
        r['false_alerts'] += len([a for a in al if a not in used])
    lead = r.pop('lead_s')
    r['median_lead_s'] = float(np.median(lead)) if lead else None
    r['false_alerts_per_hour'] = r['false_alerts'] / max(r['hours'], 1)
    return r

def main():
    rng = np.random.default_rng(SEED)
    plan = [('train', f'P{i:03d}') for i in range(72)] + [('val', f'Q{i:03d}') for i in range(16)] + \
           [('test', f'R{i:03d}') for i in range(32)]
    traits = {}
    jobs = []
    for split, cid in plan:
        tr = g.child_traits(rng, cid); tr['precursor_gain'] = float(rng.uniform(.3, 1.0)); traits[cid] = tr
        for day in (1, 2, 3):
            jobs.append((split, cid, day, tr))
    cache = ROOT / 'data/predict_synthetic/days_SYNTHETIC.pkl'
    if cache.exists() and '--resim' not in sys.argv:
        res = pickle.loads(cache.read_bytes())
    else:
        with Pool() as pool:
            res = pool.map(run_day, jobs, chunksize=4)
        cache.parent.mkdir(parents=True, exist_ok=True); cache.write_bytes(pickle.dumps(res))
        if '--sim-only' in sys.argv:
            print('simulated', len(res)); return
    days = [{'split': s, 'child': c, 'day': d, 'events': ev, 'rows': out, 'seq': seq} for s, c, d, ev, out, seq in res]
    def xy(split):
        X = [x for d in days if d['split'] == split for _, x, _ in d['rows']]
        Y = [y for d in days if d['split'] == split for _, _, y in d['rows']]
        return np.array(X), np.array(Y)
    Xtr, ytr = xy('train'); Xva, yva = xy('val'); Xte, yte = xy('test')
    clf = GradientBoostingClassifier(n_estimators=120, max_depth=3, learning_rate=0.1, subsample=0.8,
                                     random_state=SEED).fit(Xtr, ytr)
    init = float(clf._raw_predict_init(Xtr[:1])[0, 0])
    trees = []
    for est in clf.estimators_[:, 0]:
        t = est.tree_
        trees.append([[int(t.feature[i]), float(t.threshold[i]), int(t.children_left[i]), int(t.children_right[i]),
                       float(t.value[i][0][0])] for i in range(t.node_count)])
    model = {'init': init, 'learning_rate': clf.learning_rate, 'trees': trees}
    pp = clf.predict_proba(Xte)[:, 1]
    for i in range(0, len(Xte), max(1, len(Xte) // 30)):
        assert abs(pf.gb_proba(model, Xte[i].tolist()) - pp[i]) < 1e-9
    val_days = [d for d in days if d['split'] == 'val']
    test_days = [d for d in days if d['split'] == 'test']
    day_probs(val_days + test_days, clf)
    th = None
    for cand in np.round(np.arange(0.20, 0.96, 0.025), 3):
        if evaluate(val_days, model, float(cand))['false_alerts_per_hour'] <= TARGET_FA_H:
            th = float(cand); break
    th = th or 0.95
    report = {'version': '0.8.0-demo', 'warning': 'Synthetic invented labels. Measures how well the model '
              'recovers the generator rule, NOT real-world prediction accuracy.',
              'horizon_s': HORIZON, 'features': pf.FEATURES,
              'windows': {'train': [len(ytr), int(ytr.sum())], 'val': [len(yva), int(yva.sum())], 'test': [len(yte), int(yte.sum())]},
              'window_auc_test': float(roc_auc_score(yte, pp)),
              'threshold': th, 'persist': PERSIST, 'cooldown_s': COOLDOWN,
              'test': evaluate(test_days, model, th),
              'test_at_other_thresholds': {str(t): evaluate(test_days, model, t) for t in (0.3, 0.5, 0.7) if t != th},
              'feature_importance': dict(zip(pf.FEATURES, [round(float(v), 4) for v in clf.feature_importances_]))}
    bundle = {'format_version': 1, 'kind': 'behavior_prediction_demo', 'training_data': 'SYNTHETIC_LABELS_ONLY',
              'horizon_s': HORIZON, 'features': pf.FEATURES, 'hist': pf.HIST, 'min_ok_8': pf.MIN_OK_8,
              'active_acc_g': pf.ACTIVE_ACC_G, 'threshold': th, 'persist': PERSIST, 'cooldown_s': COOLDOWN, **model}
    (ROOT / 'assets/models/behavior_prediction_demo_SYNTHETIC.json').write_text(json.dumps(bundle, separators=(',', ':')))
    d0 = max((d for d in test_days if d['seq']), key=lambda d: max((p or 0) for _, p in d['tp']))
    imax = max(range(len(d0['tp'])), key=lambda i: d0['tp'][i][1] or 0)
    pr = pf.Predictor(); probe = []
    for status, f, acc, t in d0['seq'][max(0, imax - 300): imax + 300]:
        x = pr.add(status, f, acc)
        probe.append({'status': status, 'features': f, 'acc_mean': acc,
                      'x': x, 'p': None if x is None else pf.gb_proba(model, x)})
    (ROOT / 'assets/models/behavior_prediction_probe.json').write_text(json.dumps(probe, separators=(',', ':')))
    (ROOT / 'data/predict_model_report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False))
    print(json.dumps(report, indent=1, ensure_ascii=False))

if __name__ == '__main__':
    main()
