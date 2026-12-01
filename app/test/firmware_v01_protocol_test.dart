import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/firmware_v01_protocol.dart';
import 'package:care_sense/services/firmware_v01_aggregator.dart';

List<int> packetBytes(int seq,{int t0=1000,bool missingGsr=false,bool badIbi=false,int event=0}) {
  final d=ByteData(firmwarePacketBytes);
  d.setUint8(0,1);d.setUint8(1,10);
  d.setUint16(2,seq,Endian.little);
  d.setUint32(4,t0,Endian.little);
  for(int i=0;i<10;i++){
    final o=8+i*15;
    d.setUint32(o,100000+i,Endian.little);
    d.setInt16(o+4,200,Endian.little);
    d.setInt16(o+6,-50,Endian.little);
    d.setInt16(o+8,980,Endian.little);
    d.setUint16(o+10,missingGsr||i%3!=0?0xFFFF:1800,Endian.little);
    d.setInt16(o+12,i==9?(badIbi?-800:800):0,Endian.little);
    d.setUint8(o+14,i==0?event:0);
  }
  return d.buffer.asUint8List();
}

void main(){
  test('Little endian v0.1 158-byte packet fields decode exactly',(){
    final p=FirmwarePacket.parse(packetBytes(0x1234,event:2,badIbi:true));
    expect(p.seq,0x1234);expect(p.t0,1000);
    expect(p.samples.length,10);
    expect(p.samples.first.ppgIr,100000);
    expect(p.samples.first.axG,.2);
    expect(p.samples.first.ayG,-.05);
    expect(p.samples.first.azG,.98);
    expect(p.samples[1].gsrRaw,isNull);
    expect(p.samples.first.gsrRaw,1800);
    expect(p.samples.first.event,2);
    expect(p.samples.last.tMs,1090);
    expect(p.samples.last.ibiMs,-800);
    expect(p.samples.last.ibiSuspect,isTrue);
    expect(p.samples.last.ibiAccepted,isFalse);
  });
  test('Split notifications and concatenated frames are recovered',(){
    final dec=FirmwarePacketDecoder();
    final one=packetBytes(65535),two=packetBytes(0,t0:1100);
    expect(dec.feed(one.sublist(0,42)),isEmpty);
    final combined=dec.feed([...one.sublist(42),...two]);
    expect(combined.length,2);
    expect(combined[0].seq,65535);expect(combined[1].seq,0);
  });
  test('Wrong length or header is rejected; unframed prefix is dropped',(){
    expect(()=>FirmwarePacket.parse(List<int>.filled(20,0)),throwsFormatException);
    final dec=FirmwarePacketDecoder();
    final results=dec.feed([5,5,5,...packetBytes(3)]);
    expect(results.single.seq,3);
    expect(dec.discardedBytes,3);
  });
  test('Serial CSV skips status and parses sparse IBI/GSR',(){
    expect(FirmwareSerialCsv.parseLine('# 60.0s: rows(ppg)=6000 gsr=1920'),isNull);
    expect(FirmwareSerialCsv.parseLine('t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event'),isNull);
    final r=FirmwareSerialCsv.parseLine('1000,24567,-801,,0.1,-0.2,1.0,,2')!;
    expect(r.ibiSuspect,isTrue);expect(r.gsrRaw,isNull);
    expect(r.event,2);expect(r.azG,1.0);
  });
  test('1Hz aggregate requires calibration for EDA, valid IBI for HR',(){
    final agg=FirmwareAggregator();
    // Simulate 3 seconds of data: negative IBI not used, GSR no µS without calibration.
    SensorReadingHolder? holder;
    for(int seq=0;seq<30;seq++){
      for(final row in FirmwarePacket.parse(packetBytes(seq,t0:1000+seq*100)).samples){
        final s=agg.add(row);
        if(s!=null)holder=SensorReadingHolder(s.hrBpm,s.edaUs,s.accRmsG);
      }
    }
    expect(holder,isNotNull);
    expect(holder!.hrBpm,closeTo(75,0.1));
    expect(holder.edaUs,isNull);
    expect(holder.accRmsG,isNotNull);
  });
  test('Verified GSR calibration converts raw ADC only when provided',(){
    final g=GsrCalibration(slopeUsPerAdc:.001,offsetUs:0);
    expect(g.convert(null),isNull);expect(g.convert(1800),closeTo(1.8,1e-9));
    final agg=FirmwareAggregator(gsrCalibration:g);
    double? eda;
    for(int seq=0;seq<10;seq++){
      for(final row in FirmwarePacket.parse(packetBytes(seq,t0:2000+seq*100)).samples){
        final r=agg.add(row);
        if(r!=null)eda=r.edaUs;
      }
    }
    expect(eda,closeTo(1.8,.0001));
  });
}
class SensorReadingHolder {
  SensorReadingHolder(this.hrBpm,this.edaUs,this.accRmsG);
  final double? hrBpm,edaUs,accRmsG;
}
