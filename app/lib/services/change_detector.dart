import 'dart:math';
import '../models/sensor_reading.dart';

enum ChangeLevel { baselineNeeded, normal, observing, check, insufficient }

class Baseline {
  const Baseline({
    required this.hrMean,
    required this.hrStd,
    required this.edaMean,
    required this.edaStd,
    required this.moveP90,
    required this.createdAt,
    required this.demo,
  });

  final double hrMean;
  final double hrStd;
  final double edaMean;
  final double edaStd;
  final double moveP90;
  final DateTime createdAt;
  final bool demo;
}

class ChangeAssessment {
  const ChangeAssessment({
    required this.level,
    required this.reason,
    required this.hrZ,
    required this.edaZ,
    required this.sustainedSeconds,
    required this.activityHigh,
  });
  final ChangeLevel level;
  final String reason;
  final double? hrZ;
  final double? edaZ;
  final int sustainedSeconds;
  final bool activityHigh;
}

class ChangeDetector {
  Baseline? baseline;
  final List<SensorReading> _calibration = [];
  final List<SensorReading> _window = [];
  DateTime? _combinedStart;
  bool _alreadyAlerted = false;
  DateTime? _lastAlertAt;
  // Demonstration parameters, not clinical thresholds.
  static const thresholdZ = 1.8;
  static const requiredDuration = Duration(seconds: 12);

  int get calibrationCount => _calibration.length;

  /// Load an explicitly simulated seven-day baseline for UI demonstrations.
  /// The values are drawn from synthetic CSV summaries; never call this for BLE.
  void loadSyntheticWeekBaseline({
    required double hrMean,
    required double hrStd,
    required double edaMean,
    required double edaStd,
    required double moveP90,
  }) {
    startCalibration();
    baseline = Baseline(
      hrMean: hrMean, hrStd: max(hrStd, 3.0),
      edaMean: edaMean, edaStd: max(edaStd, .06),
      moveP90: moveP90,
      createdAt: DateTime.now(), demo: true,
    );
  }

  void startCalibration() {
    baseline = null;
    _calibration.clear();
    _window.clear();
    _combinedStart = null;
    _alreadyAlerted = false;
    _lastAlertAt = null;
  }

  bool addCalibrationSample(SensorReading reading, {int requiredSamples = 30}) {
    if (reading.hrValid && reading.edaValid && reading.accValid &&
        reading.hrBpm != null && reading.edaUs != null && reading.movementG != null) {
      _calibration.add(reading);
    }
    if (_calibration.length < requiredSamples) return false;
    final hr = _calibration.map((e) => e.hrBpm!).toList();
    final eda = _calibration.map((e) => e.edaUs!).toList();
    final movement = _calibration.map((e) => e.movementG!).toList()..sort();
    baseline = Baseline(
      hrMean: _mean(hr),
      hrStd: max(_std(hr), 5), // numerical noise floor, not medical threshold
      edaMean: _mean(eda),
      edaStd: max(_std(eda), .25),
      moveP90: movement[((movement.length - 1) * .9).floor()],
      createdAt: DateTime.now(),
      demo: reading.source == ReadingSource.demo || reading.synthetic,
    );
    _calibration.clear();
    return true;
  }

  static double _mean(List<double> values) =>
      values.reduce((a, b) => a + b) / values.length;
  static double _std(List<double> values) {
    final m = _mean(values);
    return sqrt(values.map((x) => pow(x - m, 2).toDouble()).reduce((a, b) => a + b) /
        values.length);
  }

  ChangeAssessment assess(SensorReading reading) {
    final b = baseline;
    if (b == null) {
      return const ChangeAssessment(level: ChangeLevel.baselineNeeded,
          reason: '먼저 개인 기준선을 측정해 주세요', hrZ: null,
          edaZ: null, sustainedSeconds: 0, activityHigh: false);
    }
    _window.add(reading);
    final cutoff = reading.timestamp.subtract(const Duration(seconds: 9));
    _window.removeWhere((e) => e.timestamp.isBefore(cutoff));
    // Ignore poor-quality points instead of constructing fake values.
    final hrValues = _window.where((e) => e.hrValid && e.hrBpm != null)
        .map((e) => e.hrBpm!).toList();
    final edaValues = _window.where((e) => e.edaValid && e.edaUs != null)
        .map((e) => e.edaUs!).toList();
    final moveValues = _window.where((e) => e.accValid && e.movementG != null)
        .map((e) => e.movementG!).toList();
    if (hrValues.length < 4 || edaValues.length < 4 || moveValues.length < 4) {
      _combinedStart = null;
      _alreadyAlerted = false;
      return const ChangeAssessment(level: ChangeLevel.insufficient,
          reason: '유효한 센서 데이터가 부족해요', hrZ: null,
          edaZ: null, sustainedSeconds: 0, activityHigh: false);
    }
    final hrZ = (_mean(hrValues) - b.hrMean) / b.hrStd;
    final edaZ = (_mean(edaValues) - b.edaMean) / b.edaStd;
    // Movement is contextual information; do not treat repetitive movements as harmful.
    final active = _mean(moveValues) > max(b.moveP90 * 2, .20);
    final combined = hrZ > thresholdZ && edaZ > thresholdZ;
    if (!combined || active) {
      _combinedStart = null;
      _alreadyAlerted = false;
    } else {
      _combinedStart ??= reading.timestamp;
    }
    final held = _combinedStart == null ? 0 :
        reading.timestamp.difference(_combinedStart!).inSeconds;
    if (active && combined) {
      return ChangeAssessment(level: ChangeLevel.observing,
          reason: '활동 중 생체신호 변화 — 움직임 영향 확인',
          hrZ: hrZ, edaZ: edaZ, sustainedSeconds: 0, activityHigh: true);
    }
    if (held >= requiredDuration.inSeconds) {
      return ChangeAssessment(level: ChangeLevel.check,
          reason: '복합 신호 변화가 지속돼요 · 보호자가 상태를 확인해 주세요',
          hrZ: hrZ, edaZ: edaZ, sustainedSeconds: held, activityHigh: false);
    }
    if (hrZ > thresholdZ || edaZ > thresholdZ) {
      return ChangeAssessment(level: ChangeLevel.observing,
          reason: '평소와 다른 신호 변화가 관찰돼요',
          hrZ: hrZ, edaZ: edaZ, sustainedSeconds: held, activityHigh: active);
    }
    return ChangeAssessment(level: ChangeLevel.normal,
        reason: '측정된 신호가 기준 범위와 비슷해요',
        hrZ: hrZ, edaZ: edaZ, sustainedSeconds: 0, activityHigh: active);
  }

  bool consumeNewAlert(ChangeAssessment assessment) {
    if (assessment.level != ChangeLevel.check || _alreadyAlerted) return false;
    final now = DateTime.now();
    // Test/simulation can be repeated quickly; real streaming avoids alarm storms.
    final cooldown = baseline?.demo == true
        ? const Duration(seconds: 20) : const Duration(minutes: 5);
    if (_lastAlertAt != null && now.difference(_lastAlertAt!) < cooldown) {
      return false;
    }
    _lastAlertAt = now;
    _alreadyAlerted = true;
    return true;
  }
}
