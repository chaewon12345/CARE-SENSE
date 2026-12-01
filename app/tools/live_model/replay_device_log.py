#!/usr/bin/env python3
"""Replay a PlatformIO `device-monitor-*.log` (firmware serial CSV
t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event) through the exact in-app live
pipeline and print what the app would have done: baseline result, alerts,
GSR saturation / step holds, BOOT markers (event>0).

Usage:
  python3 tools/live_model/replay_device_log.py data/hw3_real/device-monitor-261129-173149.log
  python3 tools/live_model/replay_device_log.py LOG --start 370 1160    # baseline button times [s]

Without --start, a baseline is (re)started 5 s after the GSR comes back into
skin contact after each removal (>= 20 s without contact). Not an accuracy test.
"""
import argparse, datetime as dt, json, re, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import live_features as lf
ROOT = Path(__file__).resolve().parents[2]


def rows(path):
    for line in open(path, errors='replace'):
        if line.startswith('#'):
            continue
        p = line.rstrip('\n').split(',')
        if len(p) < 9:
            continue
        try:
            t = int(p[0])
            ibi = int(float(p[2])) if p[2] else None
            g = int(float(p[3])) if p[3] else None
            ax, ay, az = float(p[4]), float(p[5]), float(p[6])
            ev = int(float(p[8])) if p[8] else 0
        except ValueError:
            continue
        yield t, ibi, g, ax, ay, az, ev


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('log')
    ap.add_argument('--start', type=float, nargs='*', help='baseline button times [s from log start]')
    a = ap.parse_args()
    m = json.loads((ROOT / 'assets/models/live_population_isolation_forest.json').read_text())
    scorer = lambda f: lf.score_trees(m['trees'], m['max_samples'], f)
    ag = lf.Aggregator(); sec = []; ev_max = 0; t0 = None
    for t, ibi, g, ax, ay, az, ev in rows(a.log):
        t0 = t if t0 is None else t0
        ev_max = max(ev_max, ev)
        o = ag.add(t, ibi, g, ax, ay, az)
        if o:
            o['event'] = ev_max; ev_max = 0
            o['s'] = (o['t_ms'] - t0) / 1000.0
            sec.append(o)
    starts = sorted(a.start or [])
    if not a.start:
        off = 99
        for o in sec:
            if lf.eda_ok(o['eda']):
                if off >= 20:
                    starts.append(o['s'] + 5)
                off = 0
            else:
                off += 1
    out = []
    pipe = None; last_alert = -1e9; si = 0
    for o in sec:
        s = o['s']
        if si < len(starts) and s >= starts[si]:
            pipe = lf.LivePipeline(scorer, m['threshold']); si += 1
            out.append((s, 'BASELINE_START', ''))
        if o['event']:
            out.append((s, 'DEVICE_MARKER', f"event={o['event']} (BOOT)"))
        if pipe is None:
            continue
        e = pipe.add(o)
        for kind, detail in pipe.pop_log():
            out.append((s, kind, detail))
        if not e:
            continue
        if e['event'] == 'baseline':
            out.append((s, 'BASELINE_OK' if e['status'] == 'ok' else 'BASELINE_FAIL', e['status']))
        elif e.get('level') == 'check' and s - last_alert >= 300:
            last_alert = s
            out.append((s, 'ALERT_LIVE', f"score={e['score']:.3f} f={[round(x, 2) for x in e['features']]}"))
    # deep-breath / BOOT marker check: EDA change after each marker
    by_s = {int(o['s']): o['eda'] for o in sec}
    for o in sec:
        if not o['event']:
            continue
        s0 = int(o['s'])
        pre = [by_s.get(s0 - k) for k in range(1, 6)]
        pre = [x for x in pre if lf.eda_ok(x)]
        post = [(k, by_s.get(s0 + k)) for k in range(0, 90)]
        post = [(k, x) for k, x in post if lf.eda_ok(x)]
        if not pre or not post:
            continue
        b = sum(pre) / len(pre)
        kp, xp = max(post[:20], key=lambda q: q[1])
        back = next((k for k, x in post if k > kp and x - b <= (xp - b) / 2), None)
        out.append((o['s'] + 0.01, 'MARKER_EDA',
                    f'{b:.2f} -> peak {xp:.2f} uS ({(xp / b - 1) * 100:+.0f} %) at +{kp}s, '
                    f'half-recovery {"+%ds" % back if back is not None else "none in 90 s"}'))
    out.sort(key=lambda q: q[0])
    m0 = re.search(r'(\d{6})-(\d{6})', Path(a.log).name)
    wall0 = dt.datetime.strptime(m0.group(1) + m0.group(2), '%y%m%d%H%M%S') if m0 else None
    for s, k, d in out:
        clock = (wall0 + dt.timedelta(seconds=s)).strftime('%H:%M:%S') if wall0 else ''
        print(f'{s:8.1f}s {clock}  {k:<18} {d}')


if __name__ == '__main__':
    main()
