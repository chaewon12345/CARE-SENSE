"""Extract the raw 100 Hz firmware rows from the HW3 sensor-check workbook
into serial-CSV-format files (t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event,label)."""
import csv, sys
from pathlib import Path
import openpyxl
ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / 'data/hw3_real/HW3_sensor_check_20261126.xlsx'
SHEETS = {'원본-심박 1차': 'hr1', '원본-심박 2차': 'hr2', '원본-움직임': 'motion', '원본-땀 센서': 'gsr'}
wb = openpyxl.load_workbook(SRC, read_only=True, data_only=True)
for sheet, name in SHEETS.items():
    rows = wb[sheet].iter_rows(values_only=True)
    head = next(rows)
    lab = len(head) - 1 if len(head) >= 10 else None
    out = ROOT / f'data/hw3_real/hw3_{name}_raw.csv'
    n = 0
    with out.open('w', newline='') as f:
        w = csv.writer(f); w.writerow(['t_ms','ppg_ir','ibi_ms','gsr_raw','ax','ay','az','lux','event','label'])
        for r in rows:
            if r[0] is None: continue
            w.writerow(list(r[:9]) + [r[lab] if lab is not None else '']); n += 1
    print(name, n)
