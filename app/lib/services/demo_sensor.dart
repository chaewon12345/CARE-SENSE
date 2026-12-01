import 'dart:math';
import '../models/sensor_reading.dart';
import 'synthetic_gsr_adc.dart';

/// Synthetic values only. Not evidence of autism-related risk, stress or pain.
class DemoSensor {
  final Random _rand = Random(39);
  int tick = 0;
  String profileId = 'A';

  void selectProfile(String id) {
    assert(id == 'A' || id == 'B' || id == 'C');
    profileId = id;
    tick = 0;
    _eventRemaining = 0;
  }
  int _eventRemaining = 0;

  bool get eventActive => _eventRemaining > 0;
  void triggerScenario() => _eventRemaining = 40;

  double _noise(double scale) => (_rand.nextDouble() - .5) * scale;

  SensorReading next() {
    tick++;
    final signal = _eventRemaining > 0;
    if (_eventRemaining > 0) _eventRemaining--;
    final isB = profileId == 'B';
    final isC = profileId == 'C';
    // 'study' context only: matches the 7-day synthetic study-context
    // baseline preloaded into ChangeDetector. Values are invented.
    final hr = isC ? 90.80 : (isB ? 105.25 : 83.48);
    final eda = isC ? 2.48 : (isB ? 3.32 : 1.88);
    final rms = isC ? .080 : (isB ? .095 : .070);
    final demoEda = eda + (signal ? (isC ? .33 : .60) : 0) + _noise(.07);
    return SensorReading(
      timestamp: DateTime.now(),
      hrBpm: hr + (signal ? (isC ? 16.0 : (isB ? 21.0 : 25.0)) : 0) + _noise(isB ? 9 : 5),
      edaUs: demoEda,
      gsrRaw: SyntheticGsrAdc.fromEda(demoEda, tick: tick),
      accXG: .05 + _noise(.12),
      accYG: -.03 + _noise(.12),
      accZG: 1 + _noise(.12),
      synthetic: true,
      accRmsG: rms + (signal ? (isC ? .045 : .07) : 0) + _noise(.012),
    );
  }
}
