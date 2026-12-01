
import 'dart:math';

import '../models/sensor_reading.dart';
import 'firmware_v01_protocol.dart';

/// Takes 100 Hz PPG/ACC + sparse IBI/GSR
/// and emits one 1 Hz UI reading.
///
/// Serial output and BLE output share this same helper.
/// This is intentionally NOT a substitute for validated
/// IBI/HRV preprocessing.
class FirmwareAggregator {
  FirmwareAggregator({this.gsrCalibration});

  GsrCalibration? gsrCalibration;

  /// Mirror of HR_MOTION_HOLD_G in tools/live_model/live_features.py.
  static const hrMotionHoldG = 0.25;

  final List<FirmwareSample> _window = [];
  final List<int> _goodIbis = [];

  int? _lastIbiAtMs;
  int? _previousTms;
  int? _latestGsrRaw;

  int? lastPpgIr;
  int? lastIbiMs;

  int invalidIbis = 0;
  int lastEvent = 0;
  int samplesTotal = 0;

  void reset({bool clearCalibration = false}) {
    _window.clear();
    _goodIbis.clear();

    _lastIbiAtMs = null;
    _previousTms = null;
    _latestGsrRaw = null;

    lastPpgIr = null;
    lastIbiMs = null;

    lastEvent = 0;
    invalidIbis = 0;
    samplesTotal = 0;

    if (clearCalibration) {
      gsrCalibration = null;
    }
  }

  void dropIncompleteWindow() => _window.clear();

  SensorReading? add(FirmwareSample r) {
    // ESP32 millis wraps after ~49.7 days;
    // unsigned subtraction handles this.
    if (_previousTms != null) {
      final delta = (r.tMs - _previousTms!) & 0xFFFFFFFF;

      if (delta > 50 || delta == 0) {
        _window.clear();
      }
    }

    _previousTms = r.tMs;

    samplesTotal++;
    lastPpgIr = r.ppgIr;

    if (r.gsrRaw != null) {
      _latestGsrRaw = r.gsrRaw;
    }

    if (r.event > 0) {
      lastEvent = r.event;
    }

    if (r.ibiMs != null) {
      lastIbiMs = r.ibiMs;

      if (r.ibiAccepted) {
        _goodIbis.add(r.ibiMs!);

        if (_goodIbis.length > 5) {
          _goodIbis.removeAt(0);
        }

        _lastIbiAtMs = r.tMs;
      } else {
        invalidIbis++;
      }
    }

    _window.add(r);

    if (_window.length < 100) {
      return null;
    }

    final records = List<FirmwareSample>.of(_window);
    _window.clear();

    final now = records.last.tMs;
    final eventInSecond = records.fold<int>(0, (m, s) => max(m, s.event));

    final recentIbi =
        _lastIbiAtMs != null &&
        ((now - _lastIbiAtMs!) & 0xFFFFFFFF) < 8000;

    double? hr;

    if (recentIbi && _goodIbis.length >= 3) {
      final ibis = List<int>.of(_goodIbis)..sort();
      final middle = ibis[ibis.length ~/ 2];

      hr = 60000 / middle;
    }

    // Raw ADC values are NOT already microSiemens.
    // No calibration => invalid EDA.
    final edaMeasurements = <double>[];

    if (gsrCalibration != null) {
      for (final s in records) {
        final v = gsrCalibration!.convert(s.gsrRaw);

        if (v != null) {
          edaMeasurements.add(v);
        }
      }
    }

    final eda = edaMeasurements.length >= 20
        ? edaMeasurements.reduce((a, b) => a + b) /
            edaMeasurements.length
        : null;

    // Gravity-separated movement proxy
    // via a low-pass gravity estimate.
    final validAcc = records
        .where(
          (s) =>
              s.axG.abs() <= 8.1 &&
              s.ayG.abs() <= 8.1 &&
              s.azG.abs() <= 8.1,
        )
        .toList();

    double? dynamicRms;

    if (validAcc.length >= 80) {
      double gx = validAcc.first.axG;
      double gy = validAcc.first.ayG;
      double gz = validAcc.first.azG;

      double sum = 0;

      for (final s in validAcc) {
        gx = .98 * gx + .02 * s.axG;
        gy = .98 * gy + .02 * s.ayG;
        gz = .98 * gz + .02 * s.azG;

        sum += (
          pow(s.axG - gx, 2) +
          pow(s.ayG - gy, 2) +
          pow(s.azG - gz, 2)
        ).toDouble();
      }

      dynamicRms = sqrt(sum / validAcc.length);
    }

    // v0.7.1: PPG counts vibration as beats (HW3: 136 bpm while shaking).
    // Above this 1 s movement level HR is reported as unavailable.
    if (hr != null && dynamicRms != null && dynamicRms > hrMotionHoldG) {
      hr = null;
    }

    return SensorReading(
      timestamp: DateTime.now(),
      hrBpm: hr,
      edaUs: eda,

      // Latest raw GSR ADC value.
      // This is independent of EDA calibration.
      gsrRaw: _latestGsrRaw,

      accRmsG: dynamicRms,

      // Last raw 3-axis sample for convenience,
      // never for 1 Hz RMS.
      accXG: records.last.axG,
      accYG: records.last.ayG,
      accZG: records.last.azG,

      hrValid: hr != null,
      edaValid: eda != null,
      accValid: dynamicRms != null,
      source: ReadingSource.ble,
      synthetic: false,
      deviceTms: now,
      event: eventInSecond,
    );
  }
}
