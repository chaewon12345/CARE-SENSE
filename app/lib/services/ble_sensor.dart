import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import '../models/sensor_reading.dart';
import 'firmware_v01_protocol.dart';
import 'firmware_v01_aggregator.dart';
import 'gsr_rx_diagnostics.dart';

/// HW2 binary v0.1 GATT BLE receiver. Never feeds synthetic A/B models.
/// 158 bytes/packet, 100 ms/packet, 10 rows of 100 Hz sensor data.
class BleSensor extends ChangeNotifier {
  final List<ScanResult> devices=[];
  final StreamController<SensorReading> _readingCtrl=StreamController.broadcast();
  final StreamController<FirmwareSample> _rawCtrl=StreamController.broadcast();
  Stream<SensorReading> get readings=>_readingCtrl.stream;
  Stream<FirmwareSample> get rawSamples=>_rawCtrl.stream;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _notify;
  BluetoothCharacteristic? _write;
  StreamSubscription<List<ScanResult>>? _scanSub;
  StreamSubscription<List<int>>? _dataSub;
  StreamSubscription<BluetoothConnectionState>? _connectionSub;
  final FirmwarePacketDecoder _decoder=FirmwarePacketDecoder();
  // v0.7: HW1 formula (firmware v0.3) is the default GSR conversion; it can be
  // replaced by a verified linear equation or removed in the 연결 tab.
  final FirmwareAggregator _aggregator=FirmwareAggregator(gsrCalibration:const GsrCalibration.hw1Formula());
  final GsrRxDiagnostics gsrDebug=GsrRxDiagnostics();
  int get pendingBytes=>_decoder.pendingByteCount;

  String status='미연결';
  String? lastError;
  int invalidPackets=0;
  int droppedPackets=0;
  int receivedPackets=0;
  int duplicatePackets=0;
  int? _lastPacketSeq;
  int get mtuNow=>_device?.mtuNow ?? 23;
  bool get connected=>_device!=null&&_notify!=null;
  /// True when commands (e.g. `E<code>` event markers) can be written.
  bool get canWrite=>connected&&_write!=null&&(_write!.properties.write||_write!.properties.writeWithoutResponse);
  int? get lastPpgIr=>_aggregator.lastPpgIr;
  int? get lastIbiMs=>_aggregator.lastIbiMs;
  int? get lastGsrRaw=>_aggregator.samplesTotal>0 ? _lastGsrRaw : null;
  int? _lastGsrRaw;
  int get invalidIbis=>_aggregator.invalidIbis;
  int get lastEvent=>_aggregator.lastEvent;
  GsrCalibration? get gsrCalibration=>_aggregator.gsrCalibration;

  void applyGsrCalibration(GsrCalibration calibration) {
    _aggregator.gsrCalibration=calibration;
    // Existing readings/baseline are not retroactively recalibrated.
    notifyListeners();
  }
  void removeGsrCalibration() {
    _aggregator.gsrCalibration=null;
    notifyListeners();
  }

  Future<void> scan() async {
    devices.clear();lastError=null;status='기기 검색 중';notifyListeners();
    try {
      if(!await FlutterBluePlus.isSupported)throw StateError('BLE 미지원 장치');
      await _scanSub?.cancel();
      _scanSub=FlutterBluePlus.onScanResults.listen((results) {
        for(final r in results){
          final idx=devices.indexWhere((e)=>e.device.remoteId==r.device.remoteId);
          if(idx<0){devices.add(r);}else{devices[idx]=r;}
        }
        notifyListeners();
      },onError:(Object e){lastError='$e';notifyListeners();});
      // webOptionalServices: Chrome Web Bluetooth allow-list (HW3 2026-11-28). Ignored on macOS/iOS/Android.
      await FlutterBluePlus.startScan(timeout:const Duration(seconds:7),
        webOptionalServices:[Guid(firmwareServiceUuid)]);
      status='검색 완료 · ${devices.length}개 발견';
    }catch(e){lastError='BLE 검색 실패: $e';status='검색 실패';}
    notifyListeners();
  }

  Future<void> connect(ScanResult result,{
    String serviceUuid=firmwareServiceUuid,
    String notifyUuid=firmwareNotifyUuid,
    String? writeUuid=firmwareWriteUuid,
  }) async {
    await disconnect();status='연결 중';lastError=null;notifyListeners();
    try {
      _device=result.device;
      await _device!.connect(license:License.nonprofit,timeout:const Duration(seconds:12));
      _connectionSub=_device!.connectionState.listen((state){
        if(state==BluetoothConnectionState.disconnected){
          _notify=null;_write=null;status='연결 해제됨';notifyListeners();
        }
      });
      final serviceGuid=Guid(serviceUuid.trim());
      final notifyGuid=Guid(notifyUuid.trim());
      final writeGuid=writeUuid==null||writeUuid.trim().isEmpty?null:Guid(writeUuid.trim());
      final services=await _device!.discoverServices();
      for(final service in services){
        if(service.serviceUuid!=serviceGuid)continue;
        for(final characteristic in service.characteristics){
          if(characteristic.characteristicUuid==notifyGuid)_notify=characteristic;
          if(writeGuid!=null&&characteristic.characteristicUuid==writeGuid)_write=characteristic;
        }
      }
      if(_notify==null)throw StateError('Notify UUID가 펌웨어와 일치하지 않습니다.');
      if(!_notify!.properties.notify&&!_notify!.properties.indicate) {
        throw StateError('Notify 특성이 알림을 지원하지 않습니다.');
      }
      _decoder.reset();_aggregator.reset();gsrDebug.reset();
      invalidPackets=0;receivedPackets=0;droppedPackets=0;duplicatePackets=0;
      _lastPacketSeq=null;_lastGsrRaw=null;
      _dataSub=_notify!.onValueReceived.listen(_onBytes,
        onError:(Object e){lastError='BLE 수신 오류: $e';notifyListeners();});
      await _notify!.setNotifyValue(true);
      status='연결됨 · ${result.device.platformName.isEmpty?firmwareDeviceName:result.device.platformName}';
      // iOS/macOS negotiate MTU automatically; Android requests it during connect.
      // 158 bytes per notification require ATT MTU >= 161 (team target 185).
    }catch(e){
      final message='연결 실패: $e';await disconnect();status='연결 실패';lastError=message;
    }
    notifyListeners();
  }

  void _onBytes(List<int> bytes){
    gsrDebug.onNotification(bytes.length);
    final corrupt=_decoder.malformedPackets;
    final lostBytes=_decoder.discardedBytes;
    final packets=_decoder.feed(bytes);
    invalidPackets+=_decoder.malformedPackets-corrupt;
    if(_decoder.discardedBytes>lostBytes)invalidPackets++;
    for(final packet in packets){
      // uint16 packet sequence wraps from 65535 to 0; n=1 is next in-order.
      if(_lastPacketSeq!=null){
        final diff=(packet.seq-_lastPacketSeq!)&0xFFFF;
        if(diff==0){duplicatePackets++;continue;}
        if(diff>32768){duplicatePackets++;continue;}
        if(diff>1){droppedPackets+=diff-1;_aggregator.dropIncompleteWindow();}
      }
      _lastPacketSeq=packet.seq;receivedPackets++;
      gsrDebug.onPacket(packet);
      for(final sample in packet.samples){
        if(sample.gsrRaw!=null)_lastGsrRaw=sample.gsrRaw;
        if(_rawCtrl.hasListener)_rawCtrl.add(sample);
        final r=_aggregator.add(sample);
        if(r!=null)_readingCtrl.add(r);
      }
    }
    if(packets.isNotEmpty||invalidPackets>0)notifyListeners();
  }

  /// Supported firmware commands: V3 / V0.2 / V0 / L1 / L0 / E2 / P0x3F / C0 / C1 / S.
  /// No automatic vibration on child-worn hardware. Test with HW team only.
  Future<bool> sendCommand(String command) async {
    final value=command.trim();
    final safe=RegExp(r'^(?:V(?:\d+(?:\.\d+)?)|L[01]|E\d{1,3}|P0x[0-9A-Fa-f]{1,2}|C[01]|S)$');
    if(!safe.hasMatch(value)){lastError='허용되지 않은 명령: $value';notifyListeners();return false;}
    final tx=_write;
    if(tx==null||(!tx.properties.write&&!tx.properties.writeWithoutResponse)){
      lastError='Write 특성이 없어요 (UUID: $firmwareWriteUuid)';notifyListeners();return false;
    }
    if(value.startsWith('V')){
      final seconds=double.tryParse(value.substring(1));
      if(seconds==null||seconds>3){lastError='시연용 진동은 최대 3초까지 제한';notifyListeners();return false;}
    }
    try {
      final bytes=utf8.encode(value);
      await tx.write(bytes,withoutResponse:!tx.properties.write);
      lastError=null;notifyListeners();return true;
    }catch(e){lastError='명령 전송 실패: $e';notifyListeners();return false;}
  }
  Future<bool> sendHapticTest()=>sendCommand('V0.2');

  Future<void> disconnect() async {
    await _dataSub?.cancel();await _connectionSub?.cancel();
    _dataSub=null;_connectionSub=null;_notify=null;_write=null;
    if(_device!=null){try{await _device!.disconnect();}catch(_){}}
    _device=null;status='미연결';notifyListeners();
  }

  @override void dispose(){
    _scanSub?.cancel();_dataSub?.cancel();_connectionSub?.cancel();
    _readingCtrl.close();_rawCtrl.close();super.dispose();
  }
}
