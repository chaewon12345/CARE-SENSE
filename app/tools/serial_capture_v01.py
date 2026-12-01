#!/usr/bin/env python3
"""ASD-Wearable v0.1 serial capture. Optional dependency: pip install pyserial.

Usage: python3 tools/serial_capture_v01.py /dev/cu.usbserial-XXXXX --seconds 60
Rows are written as-received, preserving empty sparse fields. Diagnostic
# lines and the CSV header do not count toward row sample rates.
"""
import argparse
import csv
import datetime as dt
import time
from pathlib import Path

COLUMNS='t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event'.split(',')

def parse_line(line):
    s=line.strip()
    if not s or s.startswith('#') or s==','.join(COLUMNS):return None
    fields=[x.strip() for x in s.split(',')]
    if len(fields)!=9:raise ValueError('Expected 9 fields, got '+str(len(fields)))
    int(fields[0]);int(fields[1]);float(fields[4]);float(fields[5]);float(fields[6])
    for pos in (2,3,8):
        if fields[pos]:int(fields[pos])
    if fields[7]:float(fields[7])
    return fields

def capture(port,seconds,destination):
    import serial
    count=gsr=bad_ibi=events=bad=0
    with serial.Serial(port,115200,timeout=1) as dev, open(destination,'w',newline='',encoding='utf-8') as f:
        writer=csv.writer(f);writer.writerow(COLUMNS)
        deadline=time.monotonic()+seconds
        while time.monotonic()<deadline:
            raw=dev.readline().decode('utf-8',errors='replace')
            if raw.startswith('#'):
                print(raw.strip())
                continue
            try:row=parse_line(raw)
            except ValueError:bad+=1;continue
            if row is None:continue
            writer.writerow(row);count+=1
            gsr+=bool(row[3])
            bad_ibi+=bool(row[2] and int(row[2])<0)
            events+=bool(row[8] and int(row[8])>0)
    print(f'{count} PPG/ACC rows ({count/seconds:.1f} Hz), {gsr} GSR ({gsr/seconds:.1f} Hz), '
          f'bad IBI={bad_ibi}, event rows={events}, malformed={bad}')
    print('Saved:',destination)

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('port',help='/dev/cu.usbserial-... or /dev/cu.SLAB_USBtoUART')
    p.add_argument('--seconds',type=int,default=60)
    p.add_argument('--output')
    a=p.parse_args()
    if a.seconds<=0:p.error('--seconds must be positive')
    out=Path(a.output or f'firmware_v01_{dt.datetime.now():%Y%m%d_%H%M%S}.csv')
    capture(a.port,a.seconds,out)
