#!/usr/bin/env python3
"""Reproducible, wholly SYNTHETIC A/B wearable-feature data for CARE:SENSE.

This does not model ASD, emotions, danger, or actual behavioral escalation.
Its only purpose is testing 7-day personalized baselines and an 8th-day UI/alert pipeline.
No real child data, and paper aggregate values are NOT patient-level risk cutoffs.
"""
from __future__ import annotations
import csv
import json
import math
import random
import statistics
from collections import defaultdict
from datetime import datetime, date, timedelta
from pathlib import Path

OUTPUT_DIR = Path(__file__).resolve().parent
SEED = 20261125
START_DAY = date(2026, 11, 1)  # illustrative synthetic dates
STEP_SECONDS = 15            # 30-second overlapping feature windows, 50% overlap
TRAIN_DAYS = 7
TOTAL_DAYS = 8
# Context-specific illustrative prototype feature distributions, NOT physiology norms.
# Values are (mean, stochastic variation scale). Mean HRV RMSSD is a rolling-estimate proxy.
PROFILES = {
    'A': {'display_name': '가상 아동 A', 'quiet': (78, 42, .075, .43, 1.75, .055),
          'study': (84, 38, .095, .60, 1.88, .070),
          'transition': (91, 35, .110, .85, 2.05, .100),
          'active_play': (112, 30, .145, 1.35, 2.32, .170)},
    'B': {'display_name': '가상 아동 B', 'quiet': (100, 29, .155, .68, 3.15, .080),
          'study': (105, 26, .180, .79, 3.32, .095),
          'transition': (112, 24, .205, 1.05, 3.48, .130),
          'active_play': (132, 20, .245, 1.60, 3.82, .210)},
    'C': {'display_name': '가상 비교 아동 C (비자폐)', 'quiet': (85, 38, .11, .52, 2.30, .065),
          'study': (91, 35, .13, .69, 2.48, .080),
          'transition': (98, 33, .15, .88, 2.67, .115),
          'active_play': (118, 27, .18, 1.45, 2.99, .180)},
}
# Note: SCR peak amplitude and tonic EDA are distinct measures.
# 6 hours/day, 09:00-15:00. Natural active movement is NOT an abnormal behavior label.
def context_at(t: datetime) -> str:
    m = t.hour * 60 + t.minute
    if m < 9 * 60 + 30: return 'quiet'
    if m < 11 * 60: return 'study'
    if m < 11 * 60 + 30: return 'transition'
    if m < 12 * 60 + 15: return 'active_play'
    if m < 13 * 60: return 'quiet'
    if m < 14 * 60 + 30: return 'study'
    return 'transition'

FIELDS = [
    'timestamp', 'person_id', 'fictional_group', 'day', 'phase', 'activity_context', 'scripted_scenario',
    'hr_bpm', 'rmssd_ms', 'scr_peak_amplitude_us', 'eda_tonic_us',
    'movement_variability_g', 'acc_rms_g', 'hr_valid', 'eda_valid', 'acc_valid',
    'synthetic', 'dataset_note', 'gsr_adc_synthetic'
]



def synthetic_gsr_adc(eda_us, timestamp):
    """Arbitrary 12-bit UI surrogate; NEVER use as physical sensor calibration."""
    tick = (timestamp.hour * 60 + timestamp.minute) * 4 + timestamp.second // 15
    ripple = (tick * 17) % 31 - 15
    return min(4095, max(0, math.floor(800 + 500 * eda_us + ripple + 0.5)))

def generate():
    rng = random.Random(SEED)
    records = []
    day_bias = {}
    for person, spec in PROFILES.items():
        for day in range(1, TOTAL_DAYS + 1):
            # Lower-frequency per-day shifts reflect realistic-looking trends (still purely invented).
            day_bias[(person, day)] = (rng.gauss(0, 1.2), rng.gauss(0, .014), rng.gauss(0, .05))
            start = datetime.combine(START_DAY + timedelta(days=day-1), datetime.min.time()) + timedelta(hours=9)
            for idx in range(6 * 60 * 60 // STEP_SECONDS):
                timestamp = start + timedelta(seconds=idx * STEP_SECONDS)
                ctx = context_at(timestamp)
                hr0, rm0, sc0, mv0, ed0, rms0 = spec[ctx]
                hr_offset, sc_offset, move_offset = day_bias[(person, day)]
                # Generate correlated short runs rather than isolated extreme random points.
                slow = math.sin(idx / 38 + (day * 1.11) + (0 if person == 'A' else .7))
                hr = hr0 + hr_offset + 1.6 * slow + rng.gauss(0, 5.5 if person == 'B' else 2.0)
                rm = rm0 - .42 * hr_offset - 1.2 * slow + rng.gauss(0, 2.0)
                scr = sc0 + sc_offset + .006 * slow + rng.gauss(0, .012)
                movement = mv0 + move_offset + .06 * slow + rng.gauss(0, .08)
                eda = ed0 + .12 * day_bias[(person, day)][1] + .025 * slow + rng.gauss(0, .035)
                acc_rms = rms0 + .006 * slow + rng.gauss(0, .014)
                scenario = 'none'
                # Synthetic day-8 multimodal shifts (NOT episodes of actual behavioral escalation).
                if day == 8 and person == 'A' and timestamp.hour == 10 and 40 <= timestamp.minute < 47:
                    scenario = 'scripted_multimodal_shift'
                    hr += 25; rm -= 13; scr += .135; eda += .55; movement += .42; acc_rms += .07
                if day == 8 and person == 'B' and timestamp.hour == 13 and 40 <= timestamp.minute < 47:
                    scenario = 'scripted_multimodal_shift'
                    hr += 21; rm -= 11; scr += .15; eda += .60; movement += .49; acc_rms += .09
                valid = True
                if day == 8 and person == 'C' and timestamp.hour == 10 and 40 <= timestamp.minute < 43:
                    # C has an invented physiological shift too. It is observational only,
                    # not used to establish typical-vs-ASD biomarker differences.
                    scenario = 'scripted_comparator_shift'
                    hr += 16; rm -= 8; scr += .085; eda += .33; movement += .27; acc_rms += .045
                if day == 8 and person == 'B' and timestamp.hour == 14 and timestamp.minute == 40:
                    scenario = 'scripted_sensor_disconnection'
                    valid = False
                row = {
                    'timestamp': timestamp.isoformat(timespec='seconds'), 'person_id': person,
                    'fictional_group': 'autistic_child' if person in ('A','B') else 'non_autistic_comparator',
                    'day': day,
                    'phase': 'baseline_training' if day <= TRAIN_DAYS else 'unseen_day8_replay',
                    'activity_context': ctx,
                    'scripted_scenario': scenario,
                    'hr_bpm': round(max(40, hr), 2), 'rmssd_ms': round(max(5, rm), 2),
                    'scr_peak_amplitude_us': round(max(.004, scr), 4),
                    'eda_tonic_us': round(max(.1, eda), 3),
                    'movement_variability_g': round(max(.02, movement), 3),
                    'acc_rms_g': round(max(.008, acc_rms), 3),
                    'hr_valid': int(valid), 'eda_valid': int(valid), 'acc_valid': int(valid),
                    'synthetic': 'true', 'dataset_note': 'SYNTHETIC_DO_NOT_USE_FOR_ASD_RISK',
                    'gsr_adc_synthetic': synthetic_gsr_adc(round(max(.1, eda), 3), timestamp) if valid else ''
                }
                records.append(row)
    return records

NUMERIC_KEYS = ['hr_bpm','rmssd_ms','scr_peak_amplitude_us','eda_tonic_us','movement_variability_g','acc_rms_g']
DIRECTION = {'hr_bpm':1, 'rmssd_ms':-1, 'scr_peak_amplitude_us':1, 'movement_variability_g':1}
# Arbitrary UI DEMO-only trigger, unrelated to clinical risk.
DEMO_Z = {'hr_bpm':1.8, 'rmssd_ms':1.5, 'scr_peak_amplitude_us':1.8, 'movement_variability_g':1.8}

def fit_baselines(records):
    groups = defaultdict(lambda: defaultdict(list))
    for r in records:
        if r['day'] > TRAIN_DAYS or not int(r['hr_valid']): continue
        group = groups[(r['person_id'],r['activity_context'])]
        for k in NUMERIC_KEYS: group[k].append(float(r[k]))
    baseline = {}
    # Avoid unrealistically tiny variance amplifying sensor noise.
    noise_floor = {'hr_bpm':3.0, 'rmssd_ms':3.0,'scr_peak_amplitude_us':.018,
                   'eda_tonic_us':.06,'movement_variability_g':.10,'acc_rms_g':.020}
    for ident, vals in groups.items():
        baseline[ident] = {}
        for k, numbers in vals.items():
            baseline[ident][k] = {
                'mean': statistics.mean(numbers),
                'std': max(statistics.pstdev(numbers), noise_floor[k]),
                'p90': sorted(numbers)[int((len(numbers)-1)*.90)],
                'n': len(numbers)
            }
    return baseline

def evaluate(records, baseline):
    replay = []
    summary = []
    # A sustained test alert requires >=2 anomalous modalities across 2 minutes;
    # known active play and low signal quality are suppressed for demo logic.
    prev_counts = {'A':0, 'B':0}; previously_alerting = {'A':False,'B':False}
    for r in records:
        if r['day'] != 8: continue
        person, ctx = r['person_id'],r['activity_context']
        ref = baseline[(person,ctx)]
        z = {k: (float(r[k])-ref[k]['mean'])/ref[k]['std'] for k in DIRECTION}
        flags = {k: (z[k]*DIRECTION[k] >= DEMO_Z[k]) for k in DIRECTION}
        count = sum(flags.values())
        valid = bool(int(r['hr_valid']) and int(r['eda_valid']) and int(r['acc_valid']))
        # Comparator C is display-only: neither trained nor scored for alerts.
        qualifies = valid and ctx != 'active_play' and count >= 2 and person in ('A', 'B')
        if person in ('A','B'):
            prev_counts[person] = prev_counts[person] + 1 if qualifies else 0
        alert = (prev_counts[person] >= 8) if person in ('A','B') else False
        new_alert = alert and not previously_alerting.get(person,False)
        if person in ('A','B'): previously_alerting[person] = alert
        replay.append({
            'timestamp':r['timestamp'],'person_id':person,'fictional_group':r['fictional_group'],
            'activity_context':ctx,
            'scripted_scenario':r['scripted_scenario'],'hr_bpm':r['hr_bpm'],
            'rmssd_ms':r['rmssd_ms'],'scr_peak_amplitude_us':r['scr_peak_amplitude_us'],
            'eda_tonic_us':r['eda_tonic_us'],'movement_variability_g':r['movement_variability_g'],
            'acc_rms_g':r['acc_rms_g'],'gsr_adc_synthetic':r['gsr_adc_synthetic'],'z_hr':round(z['hr_bpm'],2),
            'z_rmssd':round(z['rmssd_ms'],2),'z_scr':round(z['scr_peak_amplitude_us'],2),
            'z_movement':round(z['movement_variability_g'],2),
            'anomalous_modality_count':count,
            'simulated_status': 'comparator_observation_only' if person == 'C' else ('check_requested' if alert else ('observing' if qualifies else ('signal_unavailable' if not valid else 'baseline_like'))),
            'demo_new_alert':int(new_alert),'synthetic':'true'
        })
        if new_alert:
            summary.append({'person_id':person,'timestamp':r['timestamp'],
                            'message':'Synthetic signal shift: caregiver check requested; NOT behavioral-risk prediction',
                            'scripted_scenario':r['scripted_scenario']})
    return replay, summary

def write_csv(path, rows, fields=None):
    if fields is None: fields=list(rows[0])
    with Path(path).open('w',encoding='utf-8-sig',newline='') as f:
        wr=csv.DictWriter(f,fieldnames=fields)
        wr.writeheader(); wr.writerows(rows)

def main():
    data=generate()
    baselines=fit_baselines(data)
    replay,alerts=evaluate(data,baselines)
    write_csv(OUTPUT_DIR/'three_person_8days_15s_features_SYNTHETIC.csv',data,FIELDS)
    write_csv(OUTPUT_DIR/'day8_replay_with_demo_alerts_SYNTHETIC.csv',replay)
    baseline_rows=[]
    for (person,ctx), val in sorted(baselines.items()):
        baseline_rows.append({'person_id':person,
            'fictional_group':'autistic_child' if person in ('A','B') else 'non_autistic_comparator',
            'activity_context':ctx,'days_used':7,'training_samples':val['hr_bpm']['n'],
            'acc_rms_g_p90': round(val['acc_rms_g']['p90'],4),
            **{f'{k}_{t}':round(val[k][t],4) for k in NUMERIC_KEYS for t in ['mean','std']}})
    write_csv(OUTPUT_DIR/'seven_day_personalized_baselines.csv',baseline_rows)
    write_csv(OUTPUT_DIR/'day8_demo_alert_log.csv',alerts,
              ['person_id','timestamp','message','scripted_scenario'])
    note = {
        'synthetic':True,
        'description':'Entirely invented three-person demo features, training days 1-7 and independent scripted day 8',
        'original_study':'Lamb et al. (2026), https://doi.org/10.3389/fpsyt.2026.1850879',
        'no_study_data_reproduced':True,
        'fictional_group_note':'ASD and non-ASD labels are narrative only; numeric profiles have no empirical diagnostic or group-difference basis',
        'python_model_training':'Only A and B; C must not be included as model training input or used as ASD classification target',
        'paper_context':'30 students, group-level mean±SD for pre-escalation vs non-escalation windows',
        'limitations':'No real ASD behavior label or real physiological sensor signals, do not evaluate clinical ML performance',
        'sample_interval_sec':STEP_SECONDS,
        'window_duration_sec':30,
        'duration_hours_per_day':6,
        'training_days':TRAIN_DAYS,
        'thresholds':'experimental demo-only z and persistence, not medical risk cutoffs',
        'alert_count':len(alerts),
        'synthetic_gsr_adc': {'column':'gsr_adc_synthetic','not_a_calibration':True,'not_real_sensor_data':True,'model_feature':'not_used'},
        'profile_groups':{'A':'fictional autistic child','B':'fictional autistic child','C':'fictional non-autistic comparison child'},
        'alert_events':alerts
    }
    (OUTPUT_DIR/'metadata.json').write_text(json.dumps(note,ensure_ascii=False,indent=2),encoding='utf-8')
    # Demonstrate absolute-number fallacy for a single fixed HR.
    for person in ['A','B','C']:
        v=baselines[(person,'quiet')]['hr_bpm']; print(person,'quiet HR mean',round(v['mean'],2),
          'std',round(v['std'],2),'same 110bpm z',round((110-v['mean'])/v['std'],2))
    print('rows',len(data),'day8 rows',len(replay),'alerts',alerts)
    assert len(data)==3 * 8 * (6 * 60 * 60 // STEP_SECONDS)
    assert len(alerts)==2, 'Each synthetic subject expected to have one demo alert'
    assert all(a['scripted_scenario']=='scripted_multimodal_shift' for a in alerts)
    assert all(int(r['demo_new_alert'])==0 for r in replay if r['person_id']=='C')
    assert all(int(r['demo_new_alert'])==0 for r in replay if r['activity_context']=='active_play')
    assert all(int(r['demo_new_alert'])==0 for r in replay if r['scripted_scenario']=='scripted_sensor_disconnection')
    print('Validation passed.')

if __name__=='__main__':main()
