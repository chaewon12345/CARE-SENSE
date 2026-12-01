
import 'dart:convert';
import 'dart:math';

enum ReadingSource { demo, ble }

/// The BLE contract is documented in docs/HW_BLE_PROTOCOL.md.
///
/// hr_valid / eda_valid must reflect contact & motion quality.
class SensorReading {
  const SensorReading({
    required this.timestamp,
    this.hrBpm,
    this.edaUs,
    this.gsrRaw,
    this.accXG,
    this.accYG,
    this.accZG,
    this.accRmsG,
    this.hrValid = true,
    this.edaValid = true,
    this.accValid = true,
    this.source = ReadingSource.demo,
    this.synthetic = false,
    this.seq,
    this.deviceTms,
    this.event = 0,
  });

  final DateTime timestamp;

  final double? hrBpm;

  /// Calibrated skin conductance in microSiemens.
  final double? edaUs;

  /// Raw GSR ADC value before calibration.
  final int? gsrRaw;

  final double? accXG;
  final double? accYG;
  final double? accZG;

  /// 1-second dynamic-acceleration RMS after gravity removal.
  final double? accRmsG;

  final bool hrValid;
  final bool edaValid;
  final bool accValid;

  final ReadingSource source;

  /// True for explicitly simulated/test firmware.
  /// Never label as real measurement.
  final bool synthetic;

  final int? seq;

  /// ESP32 uptime (t_ms) of the last raw sample in this 1 s reading, so app
  /// events can be lined up with the serial `device-monitor-*.log`.
  final int? deviceTms;

  /// Largest firmware event marker in this second (1 = BOOT button, 0 = none).
  final int event;

  double? get movementG {
    if (!accValid) return null;

    if (accRmsG != null &&
        accRmsG!.isFinite &&
        accRmsG! >= 0) {
      return accRmsG;
    }

    if (accXG == null || accYG == null || accZG == null) {
      return null;
    }

    // Low-rate fallback only; NOT a substitute for properly filtered ACC RMS.
    final norm = sqrt(
      accXG! * accXG! +
      accYG! * accYG! +
      accZG! * accZG!,
    );

    return (norm - 1).abs();
  }

  static double? _number(dynamic value) {
    if (value == null || value is bool) return null;

    final n = value is num
        ? value.toDouble()
        : double.tryParse('$value');

    return (n != null && n.isFinite) ? n : null;
  }

  static SensorReading fromJsonLine(
    String line, {
    DateTime? receivedAt,
  }) {
    final data = jsonDecode(line);

    if (data is! Map<String, dynamic>) {
      throw const FormatException('JSON object required');
    }

    // Prefer phone arrival time for visual synchronization
    // until clocks are aligned.
    final time = receivedAt ?? DateTime.now();

    final hr = _number(data['hr_bpm']);
    final eda = _number(data['eda_us']);
    final gsr = _number(data['gsr_raw'])?.round();

    final x = _number(data['acc_x_g'] ?? data['acc_x']);
    final y = _number(data['acc_y_g'] ?? data['acc_y']);
    final z = _number(data['acc_z_g'] ?? data['acc_z']);

    final rms = _number(data['acc_rms_g']);

    final hrValid =
        data['hr_valid'] == true &&
        hr != null &&
        hr >= 35 &&
        hr <= 220;

    final edaValid =
        data['eda_valid'] == true &&
        eda != null &&
        eda >= 0 &&
        eda <= 100;

    final accValid =
        data['acc_valid'] == true &&
        ((rms != null && rms >= 0 && rms < 20) ||
            (x != null && y != null && z != null));

    return SensorReading(
      timestamp: time,
      seq: (data['seq'] as num?)?.toInt(),
      hrBpm: hrValid ? hr : null,
      edaUs: edaValid ? eda : null,
      gsrRaw: gsr,
      accXG: x,
      accYG: y,
      accZG: z,
      accRmsG: rms,
      hrValid: hrValid,
      edaValid: edaValid,
      accValid: accValid,
      synthetic: data['synthetic'] == true,
      source: ReadingSource.ble,
    );
  }
}
