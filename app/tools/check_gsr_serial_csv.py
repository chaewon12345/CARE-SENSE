#!/usr/bin/env python3
"""Summarize sparse GSR ADC samples from HW2 firmware serial CSV (115200)."""
import csv, sys
from pathlib import Path

if len(sys.argv) != 2:
    print('Usage: python3 tools/check_gsr_serial_csv.py capture.csv')
    raise SystemExit(2)
path=Path(sys.argv[1])
rows=valid=empty=zero=0
first=last=None
vals=[]
with path.open(encoding='utf-8-sig',newline='') as f:
    reader=csv.reader(line for line in f if line.strip() and not line.lstrip().startswith('#') and not line.startswith('t_ms,'))
    for line in reader:
        if len(line) != 9: continue
        rows+=1
        value=line[3].strip()
        if value=='' or value.lower()=='null': empty+=1; continue
        try: num=int(value)
        except ValueError: continue
        if num==65535: empty+=1;continue
        valid+=1;zero+=num==0
        vals.append(num)
        first=first if first is not None else num
        last=num
print('CSV PPG rows:',rows)
print('GSR valid:',valid,'missing:',empty,'zeros:',zero)
print('GSR first/last:',first,last)
if vals: print('GSR ADC min/max/mean:',min(vals),max(vals),round(sum(vals)/len(vals),2))
if rows: print('GSR sampling fraction:',round(valid/rows,3),'(expected about 0.32)')
