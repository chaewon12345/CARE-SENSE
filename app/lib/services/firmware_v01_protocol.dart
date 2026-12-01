import 'dart:typed_data';
import 'dart:math';

/// Firmware v0.1: an 8-byte little-endian header and exactly ten 15-byte rows.
/// This is a transport decoder, not a medical or behavioural classifier.
const int firmwareRowBytes = 15;
const int firmwareHeaderBytes = 8;
const int firmwareSamplesPerPacket = 10;
const int firmwarePacketBytes = firmwareHeaderBytes +
    firmwareSamplesPerPacket * firmwareRowBytes; // 158
const String firmwareDeviceName = 'ASD-Wearable';
const String firmwareServiceUuid = '7a1e0001-5a1d-4c3b-9e2f-1b2c3d4e5f60';
const String firmwareNotifyUuid = '7a1e0002-5a1d-4c3b-9e2f-1b2c3d4e5f60';
const String firmwareWriteUuid = '7a1e0003-5a1d-4c3b-9e2f-1b2c3d4e5f60';

class FirmwareSample {
  const FirmwareSample({required this.tMs, required this.packetSeq,
    required this.ppgIr, required this.axG, required this.ayG,
    required this.azG, this.gsrRaw, this.ibiMs, required this.event});
  final int tMs;
  final int packetSeq;
  final int ppgIr;
  final double axG, ayG, azG;
  final int? gsrRaw;
  /// Null = no peak, positive = accepted, negative = suspected noise.
  final int? ibiMs;
  final int event;
  bool get ibiSuspect => ibiMs != null && ibiMs! < 0;
  bool get ibiAccepted => ibiMs != null && ibiMs! >= 300 && ibiMs! <= 1500;
  double get accelerationNormG => sqrt(axG*axG + ayG*ayG + azG*azG);
}

class FirmwarePacket {
  const FirmwarePacket(this.seq, this.t0, this.samples);
  final int seq;
  final int t0;
  final List<FirmwareSample> samples;

  static FirmwarePacket parse(List<int> bytes) {
    if (bytes.length != firmwarePacketBytes) {
      throw FormatException('158바이트가 아닙니다: ${bytes.length}');
    }
    final data = ByteData.sublistView(Uint8List.fromList(bytes));
    final ver = data.getUint8(0);
    final count = data.getUint8(1);
    if (ver != 1 || count != firmwareSamplesPerPacket) {
      throw FormatException('버전/행 수 오류: $ver / $count');
    }
    final seq = data.getUint16(2, Endian.little);
    final t0 = data.getUint32(4, Endian.little);
    final rows = <FirmwareSample>[];
    for (int i=0; i<count; i++) {
      final o = firmwareHeaderBytes + firmwareRowBytes * i;
      final gsr = data.getUint16(o+10, Endian.little);
      final ibi = data.getInt16(o+12, Endian.little);
      rows.add(FirmwareSample(
        tMs: (t0+10*i) & 0xFFFFFFFF, packetSeq: seq,
        ppgIr: data.getUint32(o, Endian.little),
        axG: data.getInt16(o+4, Endian.little)/1000.0,
        ayG: data.getInt16(o+6, Endian.little)/1000.0,
        azG: data.getInt16(o+8, Endian.little)/1000.0,
        gsrRaw: gsr == 0xFFFF ? null : gsr,
        ibiMs: ibi == 0 ? null : ibi,
        event: data.getUint8(o+14),
      ));
    }
    return FirmwarePacket(seq, t0, rows);
  }
}

/// Handles full 158-byte notifications and contiguous split notifications.
/// Firmware must send packets in order. BLE itself does not guarantee that
/// separate split notifications can be reassembled without proper framing.
class FirmwarePacketDecoder {
  final List<int> _pending = [];
  int discardedBytes = 0;
  int malformedPackets = 0;
  int get pendingByteCount => _pending.length;

  void reset() { _pending.clear(); discardedBytes=0; malformedPackets=0; }

  List<FirmwarePacket> feed(List<int> bytes) {
    _pending.addAll(bytes);
    final out=<FirmwarePacket>[];
    while (_pending.length >= 2) {
      // Look for the v1 header. A corrupted/absent header triggers resync.
      if (_pending[0]!=1 || _pending[1]!=firmwareSamplesPerPacket) {
        _pending.removeAt(0); discardedBytes++;
        continue;
      }
      if (_pending.length < firmwarePacketBytes) break;
      try {
        out.add(FirmwarePacket.parse(_pending.sublist(0,firmwarePacketBytes)));
        _pending.removeRange(0,firmwarePacketBytes);
      } on FormatException {
        malformedPackets++;
        _pending.removeAt(0); discardedBytes++;
      }
    }
    if (_pending.length > firmwarePacketBytes*3) {
      discardedBytes += _pending.length;
      _pending.clear();malformedPackets++;
    }
    return out;
  }
}

/// Parses 115200 baud firmware serial CSV. '#' lines are status/log, not data.
class FirmwareSerialCsv {
  static FirmwareSample? parseLine(String line, {int packetSeq=0}) {
    final input=line.trim();
    if (input.isEmpty || input.startsWith('#') || input.startsWith('t_ms,')) return null;
    final cells=input.split(',');
    if (cells.length != 9) throw const FormatException('시리얼 CSV 필드 수는 9개여야 합니다.');
    int requiredInt(int i)=>int.parse(cells[i].trim());
    double requiredDouble(int i)=>double.parse(cells[i].trim());
    int? optionalInt(int i)=>cells[i].trim().isEmpty?null:int.parse(cells[i].trim());
    return FirmwareSample(tMs:requiredInt(0),packetSeq:packetSeq,
      ppgIr:requiredInt(1),ibiMs:optionalInt(2),gsrRaw:optionalInt(3),
      axG:requiredDouble(4),ayG:requiredDouble(5),azG:requiredDouble(6),
      event:optionalInt(8)??0);
  }
}

/// GSR raw ADC -> EDA (uS).
///
/// * [GsrCalibration.new]: linear equation entered by HW1.
/// * [GsrCalibration.hw1Formula]: HW1 / firmware v0.3 reference formula
///   R = (1024 + 2*adc10) * 10000 / (512 - adc10), adc10 = raw12 / 4,
///   EDA = 1e6 / R. The firmware itself marks it as NOT yet verified against
///   the circuit (ADC attenuation, reference resistor, trimmer setting).
///   Range: 0 .. 50 uS; raw >= 2048 (no contact / open) -> null.
///   Mirror of hw1_gsr_us() in tools/live_model/live_features.py.
class GsrCalibration {
  const GsrCalibration({required this.slopeUsPerAdc, required this.offsetUs})
      : hw1 = false;
  const GsrCalibration.hw1Formula()
      : slopeUsPerAdc = 0,
        offsetUs = 0,
        hw1 = true;
  final double slopeUsPerAdc;
  final double offsetUs;
  final bool hw1;

  String get label => hw1 ? 'HW1 공식 (펌웨어 v0.3, 회로 검증 전)' : '선형 보정식';

  double? convert(int? raw) {
    if (raw == null || raw < 0 || raw > 4095) return null;
    if (hw1) {
      final a = raw / 4.0;
      if (a >= 512.0) return null;
      final r = (1024.0 + 2.0 * a) * 10000.0 / (512.0 - a);
      final us = 1e6 / r;
      return us.isFinite && us >= 0 && us <= 100 ? us : null;
    }
    final value=raw*slopeUsPerAdc+offsetUs;
    return value.isFinite && value >= 0 && value <= 100 ? value : null;
  }
}
