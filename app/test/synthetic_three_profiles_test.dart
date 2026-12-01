import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/synthetic_week_profiles.dart';
import 'package:care_sense/services/demo_sensor.dart';

void main() {
  test('A/B/C have distinct study-context synthetic baselines', () {
    final m = SyntheticWeekProfiles.study;
    expect(m.keys.toSet(), {'A', 'B', 'C'});
    expect(m['A']!['hrMean'], isNot(m['B']!['hrMean']));
    expect(m['C']!['edaMean'], isNot(m['B']!['edaMean']));
  });
  test('C synthetic profile is selectable for observation', () {
    final demo = DemoSensor();
    demo.selectProfile('C');
    expect(demo.profileId, 'C');
    expect(demo.next().synthetic, true);
  });
}
