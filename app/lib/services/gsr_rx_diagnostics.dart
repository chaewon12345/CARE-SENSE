/// Receive-side transport diagnostics for HW2 firmware v0.1.
/// No calibration or clinical inference takes place here.
import 'firmware_v01_protocol.dart';

class GsrRxDiagnostics {
  int notificationCount = 0;
  int totalNotifyBytes = 0;
  int lastNotifySize = 0;
  int? firstNotifySize;
  int minNotifySize = 0;
  int maxNotifySize = 0;
  int decodedPackets = 0;
  int decodedRows = 0;
  int validRawSamples = 0;
  int missingRawSamples = 0;
  int zeroRawSamples = 0;
  int? latestRaw;
  int? firstRaw;
  DateTime? lastNotificationAt;
  DateTime? lastGsrAt;
  final List<int> recentRaw = [];

  void reset() {
    notificationCount = 0;
    totalNotifyBytes = 0;
    lastNotifySize = 0;
    firstNotifySize = null;
    minNotifySize = 0;
    maxNotifySize = 0;
    decodedPackets = 0;
    decodedRows = 0;
    validRawSamples = 0;
    missingRawSamples = 0;
    zeroRawSamples = 0;
    latestRaw = null;
    firstRaw = null;
    lastNotificationAt = null;
    lastGsrAt = null;
    recentRaw.clear();
  }

  void onNotification(int byteLength) {
    notificationCount++;
    totalNotifyBytes += byteLength;
    lastNotifySize = byteLength;
    firstNotifySize ??= byteLength;
    if (notificationCount == 1 || byteLength < minNotifySize) minNotifySize = byteLength;
    if (byteLength > maxNotifySize) maxNotifySize = byteLength;
    lastNotificationAt = DateTime.now();
  }

  void onPacket(FirmwarePacket packet) {
    decodedPackets++;
    for (final sample in packet.samples) {
      decodedRows++;
      final value = sample.gsrRaw;
      if (value == null) {
        missingRawSamples++;
        continue;
      }
      validRawSamples++;
      if (value == 0) zeroRawSamples++;
      latestRaw = value;
      firstRaw ??= value;
      lastGsrAt = DateTime.now();
      recentRaw.add(value);
      if (recentRaw.length > 120) recentRaw.removeRange(0, recentRaw.length - 120);
    }
  }

  String get diagnosis {
    if (notificationCount == 0) return 'BLE notify 수신 없음: 연결·Notify UUID·ESP32 송신 확인';
    if (decodedPackets == 0) return 'BLE 바이트 수신 중이나 158B 패킷 미완성: MTU·분할·바이너리 프레이밍 확인';
    if (validRawSamples == 0) return 'BLE 패킷 수신됨, GSR은 전부 0xFFFF: 펌웨어 BLE 패킹/샘플링 확인';
    return 'BLE 원시 GSR 수신 성공. EDA(µS)는 별도 센서 보정이 필요함';
  }
}
