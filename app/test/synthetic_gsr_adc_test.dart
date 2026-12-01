import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/day8_replay.dart';
import 'package:care_sense/services/demo_sensor.dart';
import 'package:care_sense/services/synthetic_gsr_adc.dart';
import 'package:care_sense/models/sensor_reading.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('demo ADC is deterministic and 12-bit only', () {
    final first = SyntheticGsrAdc.fromEda(2.14, tick: 2160);
    expect(first, isNotNull);
    expect(first, inInclusiveRange(0, 4095));
    expect(first, SyntheticGsrAdc.fromEda(2.14, tick: 2160));
    expect(SyntheticGsrAdc.fromEda(-1.0, tick: 0), isNull);
    expect(SyntheticGsrAdc.fromEda(double.nan, tick: 0), isNull);
    expect(SyntheticGsrAdc.fromEda(1000, tick: 0), 4095);
  });

  test('all three replay profiles show simulated ADC, excluding missing samples', () async {
    final replay = await Day8Replay.load();
    for (final p in ['A', 'B', 'C']) {
      final frames = replay.frames(p);
      expect(frames.length, 1440);
      for (final frame in frames) {
        final sensor = frame.asSensorReading();
        expect(sensor.synthetic, isTrue);
        expect(sensor.source, ReadingSource.demo);
        if (frame.valid) {
          expect(sensor.gsrRaw, inInclusiveRange(0, 4095));
          expect(sensor.edaUs, isNotNull);
        } else {
          expect(sensor.gsrRaw, isNull);
          expect(sensor.edaUs, isNull);
        }
      }
    }
  });

  test('older in-memory demo generator also sets synthetic ADC', () {
    final old = DemoSensor()..selectProfile('B');
    final reading = old.next();
    expect(reading.gsrRaw, inInclusiveRange(0, 4095));
    expect(reading.synthetic, isTrue);
    expect(reading.edaUs, isNotNull);
  });

  test('BLE readings never synthesize raw ADC from calibrated EDA', () {
    final reading = SensorReading.fromJsonLine(
      '{"hr_bpm":85,"hr_valid":true,"eda_us":2.12,"eda_valid":true,'
      '"acc_rms_g":0.05,"acc_valid":true}',
    );
    expect(reading.source, ReadingSource.ble);
    expect(reading.edaUs, 2.12);
    expect(reading.gsrRaw, isNull);
  });
}
