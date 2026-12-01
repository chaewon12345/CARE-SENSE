import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/firmware_v01_protocol.dart';
import 'package:care_sense/services/gsr_rx_diagnostics.dart';

List<int> makePacket({required bool allMissing}) {
  final d=ByteData(firmwarePacketBytes);
  d.setUint8(0,1);d.setUint8(1,10);
  d.setUint16(2,3,Endian.little);d.setUint32(4,1000,Endian.little);
  for (int i=0;i<10;i++) {
    final o=8+i*15;
    d.setUint32(o,12000+i,Endian.little);
    d.setInt16(o+8,1000,Endian.little);
    d.setUint16(o+10,allMissing || i%3!=0?0xFFFF:2200+i,Endian.little);
  }
  return d.buffer.asUint8List();
}

void main() {
  test('raw GSR is observed immediately, independent of 1Hz summaries', () {
    final debug=GsrRxDiagnostics();
    final bytes=makePacket(allMissing:false);
    debug.onNotification(bytes.length);
    debug.onPacket(FirmwarePacket.parse(bytes));
    expect(debug.notificationCount,1);
    expect(debug.validRawSamples,4);
    expect(debug.missingRawSamples,6);
    expect(debug.latestRaw,2209);
    expect(debug.diagnosis,contains('원시 GSR 수신 성공'));
  });
  test('all 0xFFFF reports a firmware BLE-field diagnostic', () {
    final debug=GsrRxDiagnostics();
    final bytes=makePacket(allMissing:true);
    debug.onNotification(bytes.length);
    debug.onPacket(FirmwarePacket.parse(bytes));
    expect(debug.validRawSamples,0);
    expect(debug.missingRawSamples,10);
    expect(debug.diagnosis,contains('0xFFFF'));
  });
  test('bytes without a complete valid frame are distinguished', () {
    final debug=GsrRxDiagnostics();
    debug.onNotification(22);
    expect(debug.diagnosis,contains('미완성'));
  });
}
