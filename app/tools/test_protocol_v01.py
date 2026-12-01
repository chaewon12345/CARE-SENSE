"""Hardware-independent Python reference test for firmware v0.1 binary and CSV."""
import importlib.util
import struct
from pathlib import Path

path=Path(__file__).with_name('serial_capture_v01.py')
spec=importlib.util.spec_from_file_location('serial_capture_v01',path)
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
assert module.parse_line('# 60.0s rows=6000') is None
assert module.parse_line('t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event') is None
assert module.parse_line('1000,12000,-800,,0.1,0.2,0.9,,2')[2]=='-800'
fmt='<IhhhHhB'
buf=bytearray(struct.pack('<BBHI',1,10,65535,1234))
for i in range(10):
    buf+=struct.pack(fmt,12000+i,200,-100,1000,0xFFFF if i%3 else 1234,-800 if i==9 else 0,2 if i==0 else 0)
assert len(buf)==158
ver,n,seq,t0=struct.unpack_from('<BBHI',buf,0)
assert(ver,n,seq,t0)==(1,10,65535,1234)
for i in range(n):
    ppg,ax,ay,az,gsr,ibi,ev=struct.unpack_from(fmt,buf,8+15*i)
    assert(ppg,ax,ay,az)==(12000+i,200,-100,1000)
    if i==9:assert ibi==-800
    if i==1:assert gsr==0xFFFF
print('PASS: 158-byte little-endian fixture, sparse fields, negative IBI, serial CSV')
