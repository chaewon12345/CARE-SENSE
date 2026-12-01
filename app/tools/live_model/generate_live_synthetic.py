#!/usr/bin/env python3
"""Generate WHOLLY SYNTHETIC 1 Hz 'BLE-format' data for fictional autistic children.

Every value is invented. Nothing here comes from a real child. The generator only
borrows *sensor characteristics* measured by HW3 on an adult tester (2026-11-26):
  * HR: 1 Hz HR from the IBI median is missing a lot (valid 34-100 % per segment)
  * GSR: HW1 formula -> uS; the module sits near the 50 uS ceiling and can stick at
    raw 0 (= 50 uS); without contact it reads raw ~2000-2320 (spurious 0.4-2.5 uS)
  * ACC dynamic RMS (aggregator): desk 0.006 g, holding 0.013 g, slow shake 0.21 g,
    hard shake 1.7 g; the device can freeze -> gaps in the 1 Hz stream

Output: per-window features computed with live_features.LivePipeline (exactly the
in-app pipeline) + a few full 1 Hz day files for app/QA replay.
"""
from __future__ import annotations
import csv, gzip, json, math, sys
from pathlib import Path
import numpy as np
from multiprocessing import Pool
sys.path.insert(0, str(Path(__file__).resolve().parent))
import live_features as lf

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'data/live_synthetic'
DAY_S = 6 * 3600
PRE_S = 900   # quiet start: electrode settling + stabilisation wait + 5-min baseline
SEED = 20261127

CTX = ['quiet', 'study', 'transition', 'active_play', 'meal']
ACC_CTX = {'quiet': (0.012, 0.45), 'study': (0.025, 0.5), 'transition': (0.11, 0.5),
           'active_play': (0.42, 0.55), 'meal': (0.05, 0.5)}   # (median g, log-sd)

def child_traits(rng, cid):
    """Fictional heterogeneity (not empirical group statistics)."""
    return dict(
        cid=cid,
        age=int(rng.integers(5, 13)),
        hr_rest=float(rng.uniform(78, 108)),
        hr_move_gain=float(rng.uniform(25, 45)),
        hr_arousal_gain=float(rng.uniform(15, 35)),
        hrv_sd=float(rng.uniform(1.0, 3.5)),
        g0=float(np.exp(rng.uniform(np.log(4.0), np.log(44.0)))),   # uS, some near ceiling
        eda_gain=float(rng.uniform(0.25, 1.1)),        # blunted .. strong reactivity
        hr_quality=float(rng.uniform(0.45, 0.95)),     # share of seconds with HR
        stim_rate_h=float(rng.choice([0.0, 1.0, 3.0, 6.0], p=[.25, .3, .3, .15])),  # stereotypy bursts/h
        stim_level=float(rng.uniform(0.18, 0.6)),
        stress_rate_day=float(rng.uniform(0.5, 4.0)),  # mild everyday stress moments / day
    )

def schedule(rng):
    """School-like 6 h day. First 300 s = calm baseline (device just put on)."""
    ctx = np.empty(DAY_S, dtype=object)
    ctx[:PRE_S] = 'quiet'
    t = PRE_S
    order = ['study', 'transition', 'active_play', 'transition', 'study', 'quiet', 'meal']
    while t < DAY_S:
        c = order[int(rng.integers(len(order)))] if rng.random() < .5 else rng.choice(['study', 'transition', 'quiet', 'active_play'], p=[.45, .2, .2, .15])
        dur = {'study': (900, 2700), 'transition': (120, 600), 'active_play': (600, 1800),
               'quiet': (300, 1200), 'meal': (900, 1800)}[c]
        d = int(rng.integers(*dur))
        ctx[t:t + d] = c
        t += d
    return ctx

def ar1(rng, n, tau, sd):
    a = math.exp(-1 / tau); e = rng.normal(0, sd * math.sqrt(1 - a * a), n)
    x = np.empty(n); x[0] = rng.normal(0, sd)
    for i in range(1, n):
        x[i] = a * x[i - 1] + e[i]
    return x

def smooth(x, tau):
    a = math.exp(-1 / tau); y = np.empty_like(x); y[0] = x[0]
    for i in range(1, len(x)):
        y[i] = a * y[i - 1] + (1 - a) * x[i]
    return y

def bump(n, start, dur, peak, ramp_frac=0.6):
    """0 -> peak ramp over ramp_frac*dur, hold, then 90 s decay."""
    y = np.zeros(n); r = max(1, int(dur * ramp_frac))
    end = min(n, start + dur)
    for i in range(start, end):
        k = i - start
        y[i] = peak * min(1.0, k / r)
    for i in range(end, min(n, end + 90)):
        y[i] = peak * math.exp(-(i - end) / 30)
    return y

def inject_behaviors(rng, tr, plan, arousal, move, ctx, events):
    """FICTIONAL challenging-behaviour episodes for the prediction demo.
    plan: list of (kind, onset_s). kinds: precursor_behavior | sudden_behavior | false_precursor.
    The precursor/behaviour physiology is an invented rule, not empirical."""
    n = len(arousal)
    for kind, onset in plan:
        gain = tr.get('precursor_gain', 0.7)
        if kind in ('precursor_behavior', 'false_precursor'):
            dpre = int(rng.integers(180, 600))
            s0 = max(0, onset - dpre)
            peak = float(rng.uniform(.35, .85)) * gain
            k = np.arange(onset - s0)
            arousal[s0:onset] += peak * (k / max(1, len(k))) ** float(rng.uniform(.7, 1.6))
            move[s0:onset] = np.minimum(move[s0:onset] * float(rng.uniform(1.0, 2.0)), 0.2)
            if kind == 'false_precursor':          # resolves on its own
                arousal[onset:onset + 120] += peak * np.exp(-np.arange(min(120, n - onset)) / 40)
        if kind in ('precursor_behavior', 'sudden_behavior'):
            d = int(rng.integers(60, 300))
            e = min(n, onset + d)
            arousal[onset:e] += float(rng.uniform(.6, 1.0))
            arousal[e:e + 180] += .5 * np.exp(-np.arange(min(180, n - e)) / 60)
            move[onset:e] = np.maximum(move[onset:e], rng.uniform(.3, 1.1, e - onset))
            events.append({'kind': kind, 'onset_s': int(onset), 'dur_s': d})
        else:
            events.append({'kind': kind, 'onset_s': int(onset), 'dur_s': 0})

def simulate_day(rng, tr, scripted, behavior_plan=None):
    n = DAY_S
    ctx = schedule(rng)
    # ---- movement (g), stereotypy bursts are NORMAL behaviour, never targets
    med = np.array([ACC_CTX[c][0] for c in ctx]); lsd = np.array([ACC_CTX[c][1] for c in ctx])
    move = med * np.exp(lsd * ar1(rng, n, 8, 1.0))
    for _ in range(rng.poisson(tr['stim_rate_h'] * 6)):
        s = int(rng.integers(PRE_S, n - 120)); d = int(rng.integers(10, 90))
        move[s:s + d] = np.maximum(move[s:s + d], tr['stim_level'] * np.exp(rng.normal(0, .25, len(move[s:s + d]))))
    # ---- latent arousal: slow wander + mild everyday stress + play excitement
    arousal = np.clip(0.08 + ar1(rng, n, 180, 0.06), 0, None)
    arousal += np.where(ctx == 'active_play', 0.12, 0.0)
    for _ in range(rng.poisson(tr['stress_rate_day'])):
        s = int(rng.integers(PRE_S, n - 400))
        arousal += bump(n, s, int(rng.integers(40, 200)), float(rng.uniform(.15, .4)))
    labels = np.zeros(n, dtype=np.int8)   # 1 = scripted pre-escalation-like shift
    hr_bad = np.zeros(n, bool); gsr_off = np.zeros(n, bool); sat_push = np.zeros(n); freeze = np.zeros(n, bool)
    events = []
    if scripted:
        slots = sorted(rng.choice(np.arange(PRE_S + 900, n - 1500, 600), size=5, replace=False))
        kinds = ['pre_escalation', 'pre_escalation', 'excited_play', 'artifact', 'artifact']
        rng.shuffle(kinds)
        for s, k in zip(slots, kinds):
            s = int(s)
            if k == 'pre_escalation':
                d = int(rng.integers(240, 600))
                arousal += bump(n, s, d, float(rng.uniform(.55, 1.0)))
                restless = float(rng.uniform(1.0, 2.5))
                move[s:s + d] = np.minimum(move[s:s + d] * restless, 0.22)   # mostly seated/low motion
                ctx[s:s + d] = np.where(ctx[s:s + d] == 'active_play', 'study', ctx[s:s + d])
                labels[s:s + d] = 1
            elif k == 'excited_play':
                d = int(rng.integers(180, 360))
                arousal += bump(n, s, d, .45, .2)
                move[s:s + d] = np.maximum(move[s:s + d], rng.uniform(.35, .9))
            else:
                a = rng.choice(['hr_dropout', 'gsr_contact_loss', 'gsr_saturation', 'device_freeze'])
                d = int(rng.integers(60, 420))
                if a == 'hr_dropout': hr_bad[s:s + d] = True
                elif a == 'gsr_contact_loss': gsr_off[s:s + d] = True
                elif a == 'gsr_saturation': sat_push[s:s + d] = 1.0
                else: freeze[s:s + min(d, 90)] = True
                k = str(a)
            events.append({'kind': k, 'start_s': s, 'dur_s': d})
    if behavior_plan:
        inject_behaviors(rng, tr, behavior_plan, arousal, move, ctx, events)
    # ---- heart rate
    mv = smooth(np.minimum(move, 1.2), 20)
    hr_true = tr['hr_rest'] + tr['hr_move_gain'] * mv + tr['hr_arousal_gain'] * smooth(arousal, 15) \
        + ar1(rng, n, 600, 3.0) + ar1(rng, n, 4, tr['hrv_sd'])
    hr_obs = smooth(hr_true, 2.5) + rng.normal(0, 1.2, n)
    # validity Markov chain (stay prob so that stationary share = quality; worse with motion)
    q = np.clip(tr['hr_quality'] - 0.5 * np.minimum(mv, 0.8), 0.05, .98)
    valid = np.empty(n, bool); v = True
    for i in range(n):
        p_stay = 0.93 if v else 1 - (1 - 0.93) * q[i] / (1 - q[i] + 1e-6)
        p_stay = min(max(p_stay, 0.5), .995)
        v = v if rng.random() < p_stay else not v
        valid[i] = v
    art = rng.random(n) < 0.004
    for i in np.nonzero(art)[0]:
        hr_obs[i:i + int(rng.integers(2, 7))] += rng.choice([-1, 1]) * rng.uniform(10, 25)
    valid &= ~hr_bad
    valid &= (hr_obs > 40) & (hr_obs < 200)
    # ---- EDA through the real HW1 formula and 12-bit ADC
    phasic = np.zeros(n)
    rate = (0.5 + 3.0 * arousal) / 60.0
    for i in np.nonzero(rng.random(n) < rate)[0]:
        amp = rng.uniform(.02, .08) * tr['g0'] * (0.5 + arousal[i])
        k = np.arange(min(40, n - i)); phasic[i:i + len(k)] += amp * (1 - np.exp(-k / 1.5)) * np.exp(-k / 8)
    drift = 1 + ar1(rng, n, 1800, 0.08)
    g = tr['g0'] * drift * np.exp(tr['eda_gain'] * smooth(arousal, 10) + 0.25 * mv) + phasic
    # electrode settling after putting the device on (HW3: 8.5 -> ~21 uS in minutes)
    tt = np.arange(n)
    g = g * (1 - float(rng.uniform(.3, .65)) * np.exp(-tt / float(rng.uniform(60, 200))))
    # finger-motion GSR artifacts (HW3: 20 -> 48 uS, back in ~2 min); normal behaviour
    for _ in range(rng.poisson(3)):
        s0 = int(rng.integers(PRE_S, n - 300)); up = float(rng.uniform(1.8, 2.6)); hold = int(rng.integers(3, 15))
        k = np.arange(min(240, n - s0))
        g[s0:s0 + len(k)] *= np.where(k < hold, up, 1 + (up - 1) * np.exp(-(k - hold) / float(rng.uniform(25, 50))))
    g = g + sat_push * 60.0
    raw = np.array([lf.hw1_raw_from_us(x) for x in np.minimum(g, 49.999)]) + rng.normal(0, 2.0, n)
    raw = np.clip(np.round(raw), 0, 4095)
    raw[gsr_off] = rng.integers(2000, 2320, gsr_off.sum())
    eda = [lf.hw1_gsr_us(int(r)) for r in raw]
    acc_obs = np.maximum(move + rng.normal(0, 0.002, n), 0.003)
    rows = []
    for i in range(n):
        if freeze[i]:
            rows.append(None); continue
        rows.append({'t': i, 'hr': round(float(hr_obs[i]), 2) if valid[i] and acc_obs[i] <= lf.HR_MOTION_HOLD_G else None,
                     'eda': None if eda[i] is None else round(eda[i], 4),
                     'gsr_raw': int(raw[i]), 'acc': round(float(acc_obs[i]), 4),
                     'ctx': ctx[i], 'label': int(labels[i])})
    return rows, events

def windows_for_day(rows):
    """Run the in-app pipeline (no scoring) and return window feature rows."""
    p = lf.LivePipeline(scorer=lambda f: 0.0, threshold=1.0)
    out = []; base_status = None; gap = 0
    for r in rows:
        if r is None:
            gap += 1; continue
        if gap > 10: p.gap()
        gap = 0
        e = p.add(r)
        if e is None: continue
        if e['event'] == 'baseline':
            base_status = e['status']
            if p.base is None: return [], base_status
            continue
        lab = sum(x['label'] for x in p.buf) / len(p.buf)
        ctxs = [x['ctx'] for x in p.buf]
        out.append({'t_end': r['t'], 'status': e['status'],
                    'f': e['features'], 'acc_mean': e['acc_mean'],
                    'label_frac': lab, 'ctx': max(set(ctxs), key=ctxs.count)})
    return out, base_status

def run_job(job):
    split, cid, day, scripted, tr, keep = job
    day_rng = np.random.default_rng([SEED, int(cid[1:]), day, 0 if split == 'train' else (1 if split == 'test' else 2), ord(cid[0])])
    rows, events = simulate_day(day_rng, tr, scripted)
    wins, bs = windows_for_day(rows)
    if keep:
        with gzip.open(OUT / f'live_1hz_{split}_{cid}_day{day}_SYNTHETIC.csv.gz', 'wt', newline='') as g:
            gw = csv.writer(g); gw.writerow(['t_s', 'hr_bpm', 'eda_us', 'gsr_raw', 'acc_rms_g', 'context', 'scripted_label'])
            for r in rows:
                if r is not None:
                    gw.writerow([r['t'], r['hr'], r['eda'], r['gsr_raw'], r['acc'], r['ctx'], r['label']])
    return split, cid, day, events, wins, bs

def main():
    OUT.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(SEED)
    plan = ([('train', f'T{i:03d}', 3, False) for i in range(96)] +
            [('test', f'V{i:03d}', 2, True) for i in range(32)] +
            [('test_normal', f'V{i:03d}', 1, False) for i in range(32)])
    traits = {}
    meta = {'synthetic': True, 'not_real_children': True, 'seed': SEED, 'day_seconds': DAY_S,
            'features': lf.FEATURES, 'children': {}, 'events': []}
    f = gzip.open(OUT / 'live_windows_SYNTHETIC.csv.gz', 'wt', newline='')
    w = csv.writer(f)
    w.writerow(['split', 'child', 'day', 't_end_s', 'status', *lf.FEATURES, 'acc_mean_g', 'label_frac', 'context'])
    keep_days = {('test', 'V000', 1), ('test', 'V001', 1), ('test_normal', 'V002', 1)}
    jobs = []
    for split, cid, ndays, scripted in plan:
        if cid not in traits:
            traits[cid] = child_traits(rng, cid); meta['children'][cid] = traits[cid]
        for day in range(1, ndays + 1):
            jobs.append((split, cid, day, scripted, traits[cid], (split, cid, day) in keep_days))
    with Pool() as pool:
        for split, cid, day, events, wins, bs in pool.imap(run_job, jobs, chunksize=4):
            for e in events: meta['events'].append({'split': split, 'child': cid, 'day': day, **e})
            meta.setdefault('baselines', []).append({'split': split, 'child': cid, 'day': day, 'status': bs})
            for x in wins:
                fv = x['f'] or [None] * 3
                w.writerow([split, cid, day, x['t_end'], x['status'],
                            *[None if v is None else round(v, 6) for v in fv],
                            None if x['acc_mean'] is None else round(x['acc_mean'], 5),
                            round(x['label_frac'], 3), x['ctx']])
    f.close()
    (OUT / 'live_synthetic_metadata.json').write_text(json.dumps(meta, ensure_ascii=False, indent=1))

if __name__ == '__main__':
    main()
