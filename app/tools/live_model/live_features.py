"""Reference implementation of the LIVE (ESP32 BLE) feature pipeline.

This file is the single source of truth that the Dart code in
lib/services/live_novelty_pipeline.dart and the GSR formula in
lib/services/firmware_v01_protocol.dart must reproduce exactly.

Stages
  1. raw 100 Hz firmware rows  -> 1 Hz readings   (port of FirmwareAggregator)
  2. 1 Hz readings              -> personal baseline (first 300 readings)
  3. 1 Hz readings              -> 30 s windows every 15 readings -> 3 features
  4. features                   -> IsolationForest novelty score (exported trees)

NOT a clinical method. Thresholds are engineering choices for a prototype.
"""
from __future__ import annotations
import math

# ---------------------------------------------------------------- GSR (HW1)
def hw1_gsr_us(raw12):
    """HW1 / firmware v0.3 reference formula (Grove-style), 12-bit -> 10-bit.
    R = (1024 + 2*adc10) * 10000 / (512 - adc10)  [ohm]; conductance = 1e6/R [uS].
    Returns None outside the formula range (adc10 >= 512 means open/no contact).
    NOTE: firmware comments say this is NOT yet verified against the circuit."""
    if raw12 is None or raw12 < 0 or raw12 > 4095:
        return None
    a = raw12 / 4.0
    if a >= 512.0:
        return None
    r = (1024.0 + 2.0 * a) * 10000.0 / (512.0 - a)
    us = 1e6 / r
    return us if (math.isfinite(us) and 0 <= us <= 100) else None

def hw1_raw_from_us(us):
    """Inverse of hw1_gsr_us (used only by the synthetic generator)."""
    us = min(max(us, 1e-3), 49.999)
    r = 1e6 / us
    a = (512.0 * r - 1.024e7) / (r + 2e4)
    return 4.0 * a

GSR_MAX_US = 50.0           # formula ceiling at raw=0 (20 kOhm)
GSR_SATURATED_US = 49.0     # >= this is treated as "stuck at ADC floor"
# HW3 (2026-11-26): with no finger the module read raw 2000-2320, i.e. just
# around the formula limit (2048), giving spurious 0.4-2.5 uS. Below this value
# a 1 Hz EDA is treated as 'no skin contact' (depends on the module trimmer).
GSR_CONTACT_MIN_US = 2.5

def eda_ok(x):
    return x is not None and x >= GSR_CONTACT_MIN_US

HR_MOTION_HOLD_G = 0.25     # 1 s ACC RMS above this -> HR not reported

# ------------------------------------------------- 100 Hz rows -> 1 Hz reading
class Aggregator:
    """Line-by-line port of lib/services/firmware_v01_aggregator.dart."""
    def __init__(self, gsr_formula=hw1_gsr_us):
        self.conv = gsr_formula
        self.window = []
        self.good = []
        self.last_ibi_at = None
        self.prev_t = None
        self.latest_gsr = None

    def add(self, t_ms, ibi, gsr, ax, ay, az):
        if self.prev_t is not None:
            d = (t_ms - self.prev_t) & 0xFFFFFFFF
            if d > 50 or d == 0:
                self.window.clear()
        self.prev_t = t_ms
        if gsr is not None:
            self.latest_gsr = gsr
        if ibi is not None:
            if 300 <= ibi <= 1500:
                self.good.append(ibi)
                if len(self.good) > 5:
                    self.good.pop(0)
                self.last_ibi_at = t_ms
        self.window.append((t_ms, gsr, ax, ay, az))
        if len(self.window) < 100:
            return None
        rec = self.window[:]
        self.window.clear()
        now = rec[-1][0]
        recent = self.last_ibi_at is not None and ((now - self.last_ibi_at) & 0xFFFFFFFF) < 8000
        hr = None
        if recent and len(self.good) >= 3:
            s = sorted(self.good)
            hr = 60000.0 / s[len(s) // 2]
        vals = [v for v in (self.conv(g) if g is not None else None for _, g, *_ in rec) if v is not None]
        eda = sum(vals) / len(vals) if len(vals) >= 20 else None
        acc = [r for r in rec if abs(r[2]) <= 8.1 and abs(r[3]) <= 8.1 and abs(r[4]) <= 8.1]
        rms = None
        if len(acc) >= 80:
            gx, gy, gz = acc[0][2], acc[0][3], acc[0][4]
            s = 0.0
            for _, _, x, y, z in acc:
                gx = .98 * gx + .02 * x; gy = .98 * gy + .02 * y; gz = .98 * gz + .02 * z
                s += (x - gx) ** 2 + (y - gy) ** 2 + (z - gz) ** 2
            rms = math.sqrt(s / len(acc))
        # v0.7.1: PPG counts vibration as beats (HW3: 136 bpm while shaking).
        if hr is not None and rms is not None and rms > HR_MOTION_HOLD_G:
            hr = None
        return {'t_ms': now, 'hr': hr, 'eda': eda, 'gsr_raw': self.latest_gsr, 'acc': rms}

# ------------------------------------------------------ baseline and windows
BASELINE_SECONDS = 300
MIN_BASE_HR, MIN_BASE_EDA, MIN_BASE_ACC = 90, 150, 150
WINDOW, HOP = 30, 15
MIN_WIN_HR, MIN_WIN_EDA, MIN_WIN_ACC = 10, 20, 20
HR_STD_FLOOR = 3.0
ACTIVE_ACC_G = 0.25          # above: "activity" -> observe, never alert
PERSIST_WINDOWS = 3          # 3 overlapping windows = 45 s
FEATURES = ['hr_z', 'eda_log_ratio', 'acc_log10']
# v0.7.1 (HW3 test 2026-11-27/28)
STAB_MIN_S = 120            # wait at least 2 min after pressing 'baseline'
STAB_MAX_S = 600            # give up waiting after 10 min and start anyway
STAB_SPAN = 60              # stable = last 60 s ...
STAB_MIN_CONTACT = 50       # ... with >= 50 s skin contact and
STAB_MAX_DRIFT = 0.05       # |mean(last 20) - mean(first 20)| / mean <= 5 %
BASE_MAX_TREND = 0.20       # baseline fails if first-vs-last 60 s EDA differ > 20 %
SPIKE_REF_N = 10            # GSR spike: compare with median of last 10 accepted
SPIKE_RATIO = 0.5           # |x - ref| / ref > 50 % -> finger-motion artifact
SPIKE_MAX_RUN = 20          # (v0.7.1 meaning) a jump held > 20 s is reported as 'eda_step_hold'
WIN_MAX_ARTIFACT = 10       # window with >= 10 rejected GSR seconds -> hold
# v0.8.1 (device-monitor-261129: still hand, raw 896 -> 0 in 5 s, 20 -> 42-50 uS, no recovery)
# A real skin-conductance response rises and comes back down (deep breath: +17-29 %,
# back within 1 min). A sweat/electrode step jumps and stays. So a > 50 % jump is now
# held until it either comes back (= transient, data resumes) or is still there after
# STEP_CONFIRM_S (= step artifact: the EDA reference is re-anchored, no alarm).
# GSR >= GSR_SATURATED_US (ADC floor) is always rejected once a reference exists.
STEP_CONFIRM_S = 60
OFF_RESET_S = 10            # >= 10 s without skin contact = re-worn: forget the GSR reference
BASE_MAX_ARTIFACT = 30      # baseline fails if > 30 of its 300 s were rejected GSR

def _median(v):
    s = sorted(v); n = len(s)
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2.0

def _mean(v):
    return sum(v) / len(v)

def _std(v):
    m = _mean(v)
    return math.sqrt(sum((x - m) * (x - m) for x in v) / len(v))

def make_baseline(readings):
    """readings: list of dicts (hr, eda, acc may be None). Returns (baseline|None, reason)."""
    hr = [r['hr'] for r in readings if r['hr'] is not None]
    eda = [r['eda'] for r in readings if eda_ok(r['eda'])]
    acc = [r['acc'] for r in readings if r['acc'] is not None]
    if len(hr) < MIN_BASE_HR:
        return None, 'hr_insufficient'
    if len(eda) < MIN_BASE_EDA:
        return None, 'eda_insufficient'
    if len(acc) < MIN_BASE_ACC:
        return None, 'acc_insufficient'
    if sum(1 for x in eda if x >= GSR_SATURATED_US) / len(eda) > 0.5:
        return None, 'eda_saturated'
    a, b = _mean(eda[:60]), _mean(eda[-60:])
    if abs(b - a) / _mean(eda) > BASE_MAX_TREND:
        return None, 'eda_unstable'
    return {'hr_mean': _median(hr), 'hr_std': max(_std(hr), HR_STD_FLOOR),
            'eda_mean': _mean(eda), 'acc_median': _median(acc)}, 'ok'

def window_features(win, base):
    """win: list of 30 readings. Returns (features|None, status, acc_mean)."""
    hr = [r['hr'] for r in win if r['hr'] is not None]
    eda = [r['eda'] for r in win if eda_ok(r['eda'])]
    acc = [r['acc'] for r in win if r['acc'] is not None]
    if len(acc) < MIN_WIN_ACC:
        return None, 'acc_insufficient', None
    acc_mean = _mean(acc)
    if sum(1 for r in win if r.get('eda_art')) >= WIN_MAX_ARTIFACT:
        return None, 'eda_artifact', acc_mean
    if len(hr) < MIN_WIN_HR:
        return None, ('active_motion' if acc_mean > ACTIVE_ACC_G else 'hr_insufficient'), acc_mean
    if len(eda) < MIN_WIN_EDA:
        return None, 'eda_insufficient', acc_mean
    if sum(1 for x in eda if x >= GSR_SATURATED_US) / len(eda) > 0.5:
        return None, 'eda_saturated', acc_mean
    f = [(_median(hr) - base['hr_mean']) / base['hr_std'],
         math.log(_mean(eda) / base['eda_mean']),
         math.log(acc_mean + 0.01) / math.log(10)]  # = Dart log(x)/ln10
    return f, 'ok', acc_mean

class LivePipeline:
    """Mirror of LiveNoveltyPipeline (Dart). Feed 1 Hz readings in order."""
    def __init__(self, scorer=None, threshold=None):
        self.scorer, self.threshold = scorer, threshold
        self.base = None
        self.base_buf = []
        self.buf = []
        self.since = 0
        self.streak = 0
        self.stab = []          # recent EDA during stabilisation (None = no contact)
        self.stab_s = 0
        self.stabilizing = True
        self.stab_timeout = False
        self.acc_eda = []       # last accepted EDA values (spike reference)
        self.rej_run = 0
        self.rej_vals = []      # recent rejected, non-saturated EDA (new level estimate)
        self.rej_peak = 0.0
        self.sat_logged = False
        self.base_step = False  # a step artifact was confirmed during the baseline
        self.base_defer = 0
        self.log = []           # (kind, detail) event log, see pop_log()
        self.off_run = 0

    def pop_log(self):
        out, self.log = self.log, []
        return out

    def gap(self):
        self.buf.clear(); self.since = 0; self.streak = 0

    def spike_filter(self, eda):
        """Returns (eda_or_None, rejected?). Holds sudden GSR jumps until they either
        come back (transient) or are confirmed as a step artifact (re-anchor)."""
        if not eda_ok(eda):
            self.off_run += 1
            if self.off_run == OFF_RESET_S:
                self.acc_eda.clear(); self._clear_hold()
            return eda, False
        self.off_run = 0
        if len(self.acc_eda) >= 5:
            ref = _median(self.acc_eda)
            sat = eda >= GSR_SATURATED_US
            rel = abs(eda - ref) / ref
            if sat or rel > SPIKE_RATIO:
                self.rej_run += 1
                self.rej_peak = max(self.rej_peak, (eda - ref) / ref)
                if self.rej_run == 1 and eda > ref:
                    self.log.append(('EDA_JUMP', f'{ref:.2f} -> {eda:.2f} uS'))
                if sat and not self.sat_logged:
                    self.sat_logged = True
                    self.log.append(('EDA_SATURATED', f'{eda:.2f} uS (ADC floor)'))
                if not sat:
                    self.rej_vals.append(eda)
                    if len(self.rej_vals) > SPIKE_REF_N:
                        self.rej_vals.pop(0)
                if self.rej_run < STEP_CONFIRM_S or sat or len(self.rej_vals) < 5:
                    return None, True
                level = _median(self.rej_vals)
                self.log.append(('EDA_STEP_CONFIRMED',
                                 f'{ref:.2f} -> {level:.2f} uS, not back after {self.rej_run} s'))
                self._reanchor(ref, level)
                self.acc_eda.clear()          # accept the new level
            elif self.rej_run and self.rej_peak > 0:
                self.log.append(('EDA_RECOVERED',
                                 f'back after {self.rej_run} s, peak {self.rej_peak * 100:+.0f} %'))
        self._clear_hold()
        self.acc_eda.append(eda)
        if len(self.acc_eda) > SPIKE_REF_N:
            self.acc_eda.pop(0)
        return eda, False

    def _clear_hold(self):
        self.rej_run = 0
        self.rej_vals = []
        self.rej_peak = 0.0
        self.sat_logged = False

    def _reanchor(self, ref, level):
        if self.base is not None:
            old = self.base['eda_mean']
            self.base['eda_mean'] = old * level / ref
            self.log.append(('EDA_REANCHOR', f"baseline EDA {old:.2f} -> {self.base['eda_mean']:.2f} uS"))
        elif not self.stabilizing:
            self.base_step = True

    def stable_now(self):
        w = self.stab[-STAB_SPAN:]
        v = [x for x in w if x is not None]
        if len(w) < STAB_SPAN or len(v) < STAB_MIN_CONTACT:
            return False
        return abs(_mean(v[-20:]) - _mean(v[:20])) / _mean(v) <= STAB_MAX_DRIFT

    def add(self, r):
        eda, rej = self.spike_filter(r['eda'])
        r = dict(r, eda=eda, eda_art=rej)
        if self.base is None and self.stabilizing:
            self.stab_s += 1
            self.stab.append(eda if eda_ok(eda) else None)
            if len(self.stab) > STAB_SPAN:
                self.stab.pop(0)
            if self.stab_s >= STAB_MIN_S and self.stable_now():
                self.stabilizing = False
            elif self.stab_s >= STAB_MAX_S:
                self.stabilizing = False; self.stab_timeout = True
            return None
        if self.base is None:
            if len(self.base_buf) < BASELINE_SECONDS:
                self.base_buf.append(r)
            # v0.8.1: never close the baseline in the middle of a held GSR jump;
            # wait (max STEP_CONFIRM_S) to see whether it comes back.
            if len(self.base_buf) >= BASELINE_SECONDS and self.rej_run and \
                    not self.base_step and self.base_defer < STEP_CONFIRM_S:
                self.base_defer += 1
                return None
            if len(self.base_buf) >= BASELINE_SECONDS:
                if self.base_step:
                    self.base, why = None, 'eda_step'
                elif sum(1 for x in self.base_buf if x.get('eda_art')) > BASE_MAX_ARTIFACT:
                    self.base, why = None, 'eda_artifact'
                else:
                    self.base, why = make_baseline(self.base_buf)
                self.base_buf = []
                self.base_step = False
                self.base_defer = 0
                return {'event': 'baseline', 'status': why}
            return None
        self.buf.append(r)
        if len(self.buf) > WINDOW:
            self.buf.pop(0)
        self.since += 1
        if len(self.buf) < WINDOW or self.since < HOP:
            return None
        self.since = 0
        f, status, acc_mean = window_features(self.buf, self.base)
        if status == 'eda_artifact' and self.rej_run > SPIKE_MAX_RUN:
            status = 'eda_step_hold'
        out = {'event': 'window', 'status': status, 'features': f, 'acc_mean': acc_mean}
        if f is None:
            self.streak = 0
            out['level'] = 'insufficient'
            return out
        s = self.scorer(f)
        novel = s > self.threshold
        self.streak = self.streak + 1 if novel else 0
        active = acc_mean > ACTIVE_ACC_G
        out.update(score=s, novel=novel, streak=self.streak, active=active,
                   level='check' if (novel and self.streak >= PERSIST_WINDOWS and not active)
                   else ('observing' if novel else 'normal'))
        return out

# ------------------------------------------------------- exported IF scoring
def avg_path(n):
    if n <= 1: return 0.0
    if n == 2: return 1.0
    return 2.0 * (math.log(n - 1) + 0.5772156649015329) - 2.0 * (n - 1) / n

def score_trees(trees, max_samples, x):
    total = 0.0
    for nodes in trees:
        i = 0; depth = 0
        while nodes[i][0] >= 0:
            f, th, l, r, _ = nodes[i]
            i = l if x[f] <= th else r
            depth += 1
        total += depth + avg_path(nodes[i][4])
    return 2.0 ** (-(total / len(trees)) / avg_path(max_samples))
