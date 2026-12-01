"""Reference implementation of the 5-minute-ahead behaviour PREDICTION DEMO features.
Dart mirror: lib/services/behavior_predictor.dart. Input = the live pipeline's
window results (every 15 s). Uses the last 16 windows (4 min) of history.
TRAINED ON SYNTHETIC (invented) LABELS ONLY - a pipeline demo, not a validated predictor."""
import math
HIST = 16
MIN_OK_8 = 6
ACTIVE_ACC_G = 0.25
FEATURES = ['hr_z', 'eda_lr', 'acc_log', 'hr_z_1m', 'eda_lr_1m',
            'hr_slope_2m', 'eda_slope_2m', 'eda_slope_4m', 'acc_log_4m', 'active_frac_4m']

def _mean(v):
    return sum(v) / len(v)

def _slope(pairs):
    """least-squares slope of (index, value) pairs, per window (15 s)."""
    if len(pairs) < 3:
        return 0.0
    mx = _mean([p[0] for p in pairs]); my = _mean([p[1] for p in pairs])
    num = 0.0; den = 0.0
    for x, y in pairs:
        num += (x - mx) * (y - my); den += (x - mx) * (x - mx)
    return num / den if den > 0 else 0.0

class Predictor:
    def __init__(self):
        self.h = []   # (ok, features|None, acc_mean|None)

    def reset(self):
        self.h.clear()

    def add(self, status, f, acc_mean):
        self.h.append((status == 'ok', f, acc_mean))
        if len(self.h) > HIST:
            self.h.pop(0)
        return self.features()

    def features(self):
        h = self.h
        if not h or not h[-1][0]:
            return None
        last8 = h[-8:]
        ok8 = [(i, e[1]) for i, e in enumerate(last8) if e[0]]
        if len(ok8) < MIN_OK_8:
            return None
        okall = [(i, e[1]) for i, e in enumerate(h) if e[0]]
        cur = h[-1][1]
        ok4 = [e[1] for e in h[-4:] if e[0]]
        accs = [e[2] for e in h if e[2] is not None]
        eda4 = _slope([(i, f[1]) for i, f in okall]) if len(okall) >= 8 else _slope([(i, f[1]) for i, f in ok8])
        return [cur[0], cur[1], cur[2],
                _mean([f[0] for f in ok4]), _mean([f[1] for f in ok4]),
                _slope([(i, f[0]) for i, f in ok8]), _slope([(i, f[1]) for i, f in ok8]), eda4,
                math.log(_mean(accs) + 0.01) / math.log(10),
                sum(1 for a in accs if a > ACTIVE_ACC_G) / len(accs)]

def sigmoid(z):
    return 1.0 / (1.0 + math.exp(-z))

def gb_proba(model, x):
    raw = model['init']
    for nodes in model['trees']:
        i = 0
        while nodes[i][0] >= 0:
            f, th, l, r, _ = nodes[i]
            i = l if x[f] <= th else r
        raw += model['learning_rate'] * nodes[i][4]
    return sigmoid(raw)
