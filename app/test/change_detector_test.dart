import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/models/sensor_reading.dart';
import 'package:care_sense/services/change_detector.dart';

SensorReading sample(int t, {double hr = 82, double eda = 2.0, double acc = .06}) =>
    SensorReading(timestamp: DateTime.utc(2026, 11, 23).add(Duration(seconds: t)),
      hrBpm: hr, edaUs: eda, accRmsG: acc);

void main() {
  test('Requires baseline first', () {
    final detector = ChangeDetector();
    expect(detector.assess(sample(1)).level, ChangeLevel.baselineNeeded);
  });
  test('Stable samples calibrate and remain normal', () {
    final detector = ChangeDetector();
    for (var i = 0; i < 30; i++) {
      detector.addCalibrationSample(sample(i, hr: 82 + i % 3 * 0.2,
          eda: 2 + i % 2 * .01));
    }
    expect(detector.baseline, isNotNull);
    ChangeAssessment? assessment;
    for (var i = 30; i < 48; i++) {
      assessment = detector.assess(sample(i));
    }
    expect(assessment?.level, ChangeLevel.normal);
  });
  test('Sustained HR+EDA changes produce only one alert', () {
    final detector = ChangeDetector();
    for (var i = 0; i < 30; i++) {
      detector.addCalibrationSample(sample(i));
    }
    var alerts = 0;
    for (var i = 30; i < 65; i++) {
      final a = detector.assess(sample(i, hr: 110, eda: 4));
      if (detector.consumeNewAlert(a)) alerts++;
    }
    expect(alerts, 1);
  });
  test('Missing signal does not imply risk', () {
    final detector = ChangeDetector();
    for (var i = 0; i < 30; i++) { detector.addCalibrationSample(sample(i)); }
    final a = detector.assess(SensorReading(timestamp: DateTime.utc(2026,11,23),
      hrValid:false, edaValid:false, accValid:false));
    expect(a.level, ChangeLevel.insufficient);
  });
  test('Can parse BLE JSON and quality flags', () {
    final reading = SensorReading.fromJsonLine(
      '{"seq":1,"hr_bpm":93,"eda_us":2.1,"acc_rms_g":0.04,'
      '"hr_valid":true,"eda_valid":false,"acc_valid":true}',
      receivedAt: DateTime.utc(2026, 11, 23));
    expect(reading.hrBpm, 93);
    expect(reading.edaUs, null);
    expect(reading.movementG, .04);
  });
}
