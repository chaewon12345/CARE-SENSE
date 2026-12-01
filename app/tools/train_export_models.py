#!/usr/bin/env python3
"""Train per-person IsolationForest and export bit-for-bit-compatible Dart inference.

NO human data is used. No autism diagnosis or behavioral-event prediction possible.
A/B: independent seven-day fully fabricated baselines. C: display-only.
"""
from __future__ import annotations
import csv, json, math
from collections import Counter,defaultdict
from pathlib import Path
import numpy as np
from sklearn.ensemble import IsolationForest
from joblib import dump

ROOT=Path(__file__).resolve().parent.parent
CSV=ROOT/'data/three_person_8days_15s_features_SYNTHETIC.csv'
FEATURES=['hr_bpm','eda_tonic_us','acc_rms_g'] # EXACTLY ESP32 BLE 1-Hz summary packet fields
CONTEXTS=['quiet','study','transition','active_play']
FLOORS=np.array([3.,.06,.02])

def avg_path(n):
    if n <= 1: return 0.
    if n == 2: return 1.
    return 2*(math.log(n-1)+0.5772156649015329)-2*(n-1)/n

def score_exported(tree_list, max_samples, vec):
    total=0
    for tree in tree_list:
        nodes=tree
        i=0; depth=0
        while nodes[i][0] >= 0:
            f,threshold,left,right,_=nodes[i]
            i=left if vec[f]<=threshold else right
            depth+=1
        total+=depth+avg_path(nodes[i][4])
    return 2.**(-(total/len(tree_list))/avg_path(max_samples))

def main():
    with CSV.open(encoding='utf-8-sig',newline='') as f:
        rows=list(csv.DictReader(f))
    assert len(rows)==3*8*6*60*60//15
    report={'dataset':'wholly synthetic, not real ASD child data',
            'interpretation':'unsupervised signal novelty; NOT challenging-behavior prediction',
            'training_people':['A','B'],'comparison_only':['C'],
            'features':FEATURES,'training_days':list(range(1,8)),'test_day':8,
            'sample_interval_sec':15,'context':CONTEXTS,'results':{}}
    bundle={'format_version':1,'algorithm':'IsolationForest',
            'training_data':'SYNTHETIC_ONLY','interpretation':'signal_novelty_not_behavior',
            'features':FEATURES,'context':CONTEXTS,'profiles':{}}
    probes=[]
    for person in ['A','B']:
        train=[r for r in rows if r['person_id']==person and int(r['day'])<=7 and r['hr_valid']=='1' and r['eda_valid']=='1' and r['acc_valid']=='1']
        unseen=[r for r in rows if r['person_id']==person and int(r['day'])==8]
        assert len(train)==10080
        context={}
        for ctx in CONTEXTS:
            arr=np.array([[float(r[k]) for k in FEATURES] for r in train if r['activity_context']==ctx])
            context[ctx]={'mean':arr.mean(axis=0).tolist(), 'std':np.maximum(arr.std(axis=0),FLOORS).tolist(), 'count':len(arr)}
        def transform(rr):
            return np.array([[(float(r[k])-context[r['activity_context']]['mean'][i])/context[r['activity_context']]['std'][i] for i,k in enumerate(FEATURES)] for r in rr],dtype=np.float64)
        x=transform(train)
        model=IsolationForest(n_estimators=64,max_samples=256,contamination='auto',random_state=20261125+(ord(person)-65),n_jobs=-1)
        model.fit(x)
        train_scores=-model.score_samples(x)
        # Calibration threshold set from the person's training observations: top 1% are considered novel.
        threshold=float(np.quantile(train_scores,.99))
        trees=[]
        for est in model.estimators_:
            t=est.tree_
            nodes=[[int(t.feature[i]),float(t.threshold[i]),int(t.children_left[i]),int(t.children_right[i]),int(t.n_node_samples[i])] for i in range(t.node_count)]
            trees.append(nodes)
        # Audit numeric parity against scikit-learn to permit Dart to calculate EXACT model score.
        for i in [0,17,113,434,901,2501,9000]:
            v=x[i].tolist()
            want=float(train_scores[i]); got=score_exported(trees,256,v)
            assert abs(want-got)<2e-11, (want,got)
        scores=-model.score_samples(transform(unseen))
        bycase=defaultdict(lambda:{'rows':0,'score_above_threshold':0,'valid_rows':0})
        for r,s in zip(unseen,scores):
            c=bycase[r['scripted_scenario']]
            c['rows']+=1
            if r['hr_valid']=='1' and r['eda_valid']=='1' and r['acc_valid']=='1':
                c['valid_rows']+=1
                c['score_above_threshold']+=bool(s>threshold)
        for target in ('none','scripted_multimodal_shift'):
            idxs=[i for i,r in enumerate(unseen) if r['scripted_scenario']==target and r['hr_valid']=='1']
            if idxs:
                i=idxs[min(len(idxs)-1,9)]
                r=unseen[i]; ctx=r['activity_context']
                v=transform([r])[0].tolist()
                probes.append({'person':person,'context':ctx,'raw':[float(r[k]) for k in FEATURES],
                               'expected_score':float(scores[i]),'threshold':threshold,
                               'scenario':target})
        bundle['profiles'][person]={'training_days':7,'train_samples':len(train),'max_samples':256,
                                    'threshold':threshold,'stats':context,'trees':trees}
        report['results'][person]={'train_rows':len(train),'threshold_99th_training_quantile':threshold,
                                   'unseen_day8':dict(bycase), 'trees':len(trees),
                                   'note':'scripted-shift score is NOT detection accuracy on real behavior'}
        dump({'model':model,'features':FEATURES,'context':context,'threshold':threshold,'profile':person},
             ROOT/f'data/model_{person}_SYNTHETIC.joblib')
    assert set(bundle['profiles'])=={'A','B'}
    with (ROOT/'assets/models/ab_personalized_isolation_forest.json').open('w',encoding='utf-8') as f:
        json.dump(bundle,f,separators=(',',':'),ensure_ascii=False,allow_nan=False)
    (ROOT/'assets/models/parity_probe_cases.json').write_text(json.dumps(probes,indent=2,ensure_ascii=False),encoding='utf-8')
    (ROOT/'data/training_and_test_report.json').write_text(json.dumps(report,indent=2,ensure_ascii=False),encoding='utf-8')
    payload={'synthetic':True,'start_date':'2026-11-08','sample_interval_seconds':15,'window_seconds':30,
             'contexts':CONTEXTS,'fields':['time_minute','context_index','hr_bpm','eda_tonic_us','acc_rms_g','valid','scenario','gsr_adc_synthetic'],
             'profiles':{}}
    for person in ['A','B','C']:
        unseen=[r for r in rows if r['person_id']==person and int(r['day'])==8]
        frames=[]
        for r in unseen:
            ts=r['timestamp']
            minute=int(ts[11:13])*60+int(ts[14:16])+int(ts[17:19])/60
            frames.append([minute,CONTEXTS.index(r['activity_context']),round(float(r['hr_bpm']),2),
                           round(float(r['eda_tonic_us']),3),round(float(r['acc_rms_g']),3),
                           1 if r['hr_valid']=='1' and r['eda_valid']=='1' and r['acc_valid']=='1' else 0,
                           1 if r['scripted_scenario'].startswith('scripted_') and r['scripted_scenario']!='scripted_sensor_disconnection' else 0,
                           int(r['gsr_adc_synthetic']) if r.get('gsr_adc_synthetic') and r['eda_valid']=='1' else None])
        payload['profiles'][person]=frames
        assert len(frames)==1440
    payload['synthetic_gsr_note']='Demo-only ADC visualization, not a calibrated sensor or ML feature.'
    (ROOT/'assets/replay/day8_three_profiles.json').write_text(json.dumps(payload,separators=(',',':')),encoding='utf-8')
    print(json.dumps(report['results'],ensure_ascii=False,indent=2))
    print('MODEL:',(ROOT/'assets/models/ab_personalized_isolation_forest.json').stat().st_size)
if __name__=='__main__':main()
