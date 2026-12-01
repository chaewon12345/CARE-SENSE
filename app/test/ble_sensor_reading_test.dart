import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/models/sensor_reading.dart';

void main() {
  test('Synthetic BLE frame retains explicit provenance', () {
    final reading = SensorReading.fromJsonLine(
      '{"seq":7,"synthetic":true,"hr_bpm":85,"eda_us":2.1,'
      '"acc_rms_g":0.055,"hr_valid":true,"eda_valid":true,"acc_valid":true}');
    expect(reading.synthetic, true);
    expect(reading.source, ReadingSource.ble);
    expect(reading.hrBpm, 85);
    expect(reading.edaUs, 2.1);
    expect(reading.movementG, .055);
  });
  test('Uncalibrated EDA is invalid rather than a made-up value', () {
    final reading = SensorReading.fromJsonLine(
      '{"seq":8,"synthetic":false,"hr_bpm":80,"eda_us":null,'
      '"acc_rms_g":0.1,"gsr_adc_debug":1530,"hr_valid":true,'
      '"eda_valid":false,"acc_valid":true}');
    expect(reading.edaValid, false);
    expect(reading.edaUs, isNull);
    expect(reading.hrValid, true);
  });
  test('Malformed JSON must not become valid sensor signal', () {
    expect(() => SensorReading.fromJsonLine('{oops}'), throwsFormatException);
  });
}
