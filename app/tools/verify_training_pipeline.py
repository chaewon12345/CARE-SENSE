#!/usr/bin/env python3
"""Independent evidence check of model-export scoring and replay outcomes."""
from pathlib import Path
import csv,json,math
from collections import defaultdict
import numpy as np
from joblib import load
ROOT=Path(__file__).resolve().parent.parent
bundle=json.loads((ROOT/'assets/models/ab_personalized_isolation_forest.json').read_text())
probes=json.loads((ROOT/'assets/models/parity_probe_cases.json').read_text())
replay=json.loads((ROOT/'assets/replay/day8_three_profiles.json').read_text())

def c(n):
    if n<=1:return 0.
    if n==2:return 1.
    return 2*(math.log(n-1)+0.5772156649015329)-2*(n-1)/n

def exported_score(model,raw,context):
    stats=model['stats'][context]
    z=[(v-stats['mean'][i])/stats['std'][i] for i,v in enumerate(raw)]
    path=0.
    for tree in model['trees']:
        idx=depth=0
        while tree[idx][0]>=0:
            f,th,l,r,n=tree[idx]
            idx=l if z[f]<=th else r
            depth+=1
        path+=depth+c(tree[idx][4])
    return 2.**(-path/(len(model['trees'])*c(model['max_samples'])))

for p in probes:
    result=exported_score(bundle['profiles'][p['person']],p['raw'],p['context'])
    assert abs(result-p['expected_score'])<2e-11,(p,result)

rows={}
for person in ['A','B']:
    model=bundle['profiles'][person]
    frames=replay['profiles'][person]
    streak=0;alerts=[];lastidx=-9999
    scores=[]
    for i, r in enumerate(frames):
        t,ctx,hr,eda,acc,valid,scenario=r[:7]  # optional demo-only ADC field at index 7
        if not valid:streak=0;continue
        context=replay['contexts'][ctx]
        score=exported_score(model,[hr,eda,acc],context)
        scores.append((int(scenario),score))
        streak=streak+1 if score>model['threshold'] else 0
        if streak>=3 and context!='active_play' and i-lastidx>=80:
            alerts.append({'clock_minute':t,'scripted_shift':bool(scenario),'score':round(score,4)})
            lastidx=i
    rows[person]={'threshold':model['threshold'],'alerts':alerts,
                  'normal_mean_score':round(np.mean([q for flag,q in scores if not flag]),4),
                  'scripted_shift_mean_score':round(np.mean([q for flag,q in scores if flag]),4)}
    assert any(x['scripted_shift'] for x in alerts),rows
assert 'C' not in bundle['profiles']
(ROOT/'data/flutter_replay_alert_audit.json').write_text(json.dumps(rows,indent=2,ensure_ascii=False),encoding='utf-8')
print(json.dumps(rows,ensure_ascii=False,indent=2))
print('PARITY CHECK PASSED for',len(probes),'reference predictions')
