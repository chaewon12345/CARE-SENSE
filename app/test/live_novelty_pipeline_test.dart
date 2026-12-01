import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/firmware_v01_protocol.dart';
import 'package:care_sense/services/live_novelty_pipeline.dart';
import 'package:care_sense/services/event_log.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('HW1 GSR formula matches firmware v0.3 and HW bench values', () {
    const g = GsrCalibration.hw1Formula();
    expect(g.convert(2290), isNull); // no finger -> outside formula range
    expect(g.convert(2048), isNull);
    expect(g.convert(0), closeTo(50.0, 1e-9)); // 20 kOhm ceiling
    // finger on (2026-11-27): 47.2 - 51.0 kOhm  ->  ~19.6 - 21.2 uS
    expect(g.convert(894)!, closeTo(19.61, .02));
    expect(g.convert(829)!, closeTo(21.19, .02));
  });

  test('live pipeline reproduces Python reference (features, score, level)', () async {
    final model = await LiveNoveltyModel.load();
    final probes = jsonDecode(
        await rootBundle.loadString('assets/models/live_parity_probe_cases.json')) as List;
    expect(probes, isNotEmpty);
    for (final p in probes) {
      final pipe = LiveNoveltyPipeline(model)..startBaseline();
      final got = <LiveWindowResult>[];
      for (final r in p['readings'] as List) {
        double? v(int i) => (r[i] as num?)?.toDouble();
        final out = pipe.add(hr: v(0), eda: v(1), acc: v(2));
        if (out != null) got.add(out);
      }
      if (p['log_kinds'] != null) {
        // v0.8.1 real-data probe: same GSR hold / step / re-anchor decisions.
        expect(pipe.popLog().map((e) => e.kind).toList(), List<String>.from(p['log_kinds'] as List));
      }
      expect(pipe.stabSeconds, (p['stab_seconds'] as num).toInt());
      expect(pipe.stabTimedOut, p['stab_timeout']);
      final base = p['baseline'] as Map<String, dynamic>;
      expect(pipe.baseline!.hrMean, closeTo((base['hr_mean'] as num).toDouble(), 1e-9));
      expect(pipe.baseline!.edaMean, closeTo((base['eda_mean'] as num).toDouble(), 1e-9));
      final want = p['expected'] as List;
      expect(got.length, want.length);
      for (var i = 0; i < want.length; i++) {
        final w = want[i] as Map<String, dynamic>;
        expect(got[i].status, w['status']);
        expect(got[i].level.name, w['level']);
        if (w['score'] != null) {
          expect(got[i].score!, closeTo((w['score'] as num).toDouble(), 1e-9));
        }
      }
    }
  });

  test('baseline fails without GSR contact instead of inventing values', () async {
    final model = await LiveNoveltyModel.load();
    final pipe = LiveNoveltyPipeline(model)..startBaseline();
    for (var i = 0; i < model.stabMaxS + model.baselineSeconds; i++) {
      pipe.add(hr: 90, eda: null, acc: .01);
    }
    expect(pipe.stabTimedOut, isTrue);
    expect(pipe.baseline, isNull);
    expect(pipe.baselineFailure, 'eda_insufficient');
  });

  test('v0.7.1: waits for GSR to settle before the 5-minute baseline', () async {
    final model = await LiveNoveltyModel.load();
    final pipe = LiveNoveltyPipeline(model)..startBaseline();
    // electrode settling 8.5 -> 21 uS (HW3 2026-11-27): must keep waiting
    for (var t = 0; t < 150; t++) {
      pipe.add(hr: 70, eda: 21 - 12.5 * (1 - t / 150), acc: .004);
    }
    expect(pipe.stabilizing, isTrue);
    for (var t = 0; t < 70; t++) {
      pipe.add(hr: 70, eda: 21.0 + (t % 3) * .05, acc: .004);
    }
    expect(pipe.stabilizing, isFalse);
    expect(pipe.stabTimedOut, isFalse);
    expect(pipe.collecting, isTrue); // now in the 5-minute baseline
  });

  test('v0.7.1: finger-motion GSR spike is rejected, windows held', () async {
    final model = await LiveNoveltyModel.load();
    final pipe = LiveNoveltyPipeline(model)..startBaseline();
    for (var t = 0; t < 200; t++) {
      pipe.add(hr: 70, eda: 21.0 + (t % 3) * .05, acc: .004);
    }
    for (var t = 0; t < model.baselineSeconds; t++) {
      pipe.add(hr: 70 + (t % 5).toDouble(), eda: 21.0 + (t % 3) * .05, acc: .004);
    }
    expect(pipe.baseline, isNotNull);
    LiveWindowResult? last;
    for (var t = 0; t < 30; t++) {
      last = pipe.add(hr: 71, eda: t < 15 ? 48.0 : 21.0, acc: .004) ?? last;
    }
    expect(pipe.rejectedEda, 15);
    expect(last!.status, 'eda_artifact');
    expect(last.level, LiveLevel.insufficient);
  });

  // ---------------------------------------------------------------- v0.8.1
  // Same scenarios as tools/live_model/test_step_filter.py.
  Future<LiveNoveltyPipeline> settled() async {
    final model = await LiveNoveltyModel.load();
    final pipe = LiveNoveltyPipeline(model)..startBaseline();
    for (var t = 0; t < 200; t++) {
      pipe.add(hr: 70, eda: 21.0 + (t % 3) * .05, acc: .004);
    }
    for (var t = 0; t < model.baselineSeconds; t++) {
      pipe.add(hr: 70 + (t % 5).toDouble(), eda: 21.0 + (t % 3) * .05, acc: .004);
    }
    expect(pipe.baseline, isNotNull);
    pipe.popLog();
    return pipe;
  }

  test('v0.8.1: GSR step that never comes back is re-anchored, never alerts', () async {
    final pipe = await settled();
    final outs = <LiveWindowResult>[];
    for (var t = 0; t < 240; t++) {
      final r = pipe.add(hr: 71 + (t % 3).toDouble(), eda: 44.0 + (t % 3) * .1, acc: .004);
      if (r != null) outs.add(r);
    }
    final kinds = pipe.popLog().map((e) => e.kind).toList();
    expect(kinds, containsAll(['EDA_JUMP', 'EDA_STEP_CONFIRMED', 'EDA_REANCHOR']));
    expect(pipe.baseline!.edaMean, closeTo(44.1, 1.0));
    expect(outs.any((o) => o.level == LiveLevel.check), isFalse);
    expect(outs.any((o) => o.status == 'eda_step_hold'), isTrue);
    expect(outs.last.status, 'ok');
  });

  test('v0.8.1: transient GSR rise that comes back (real response) is kept', () async {
    final pipe = await settled();
    final b0 = pipe.baseline!.edaMean;
    for (var t = 0; t < 60; t++) {
      pipe.add(hr: 71, eda: t < 25 ? 34.0 : 21.0, acc: .004);
    }
    final kinds = pipe.popLog().map((e) => e.kind).toList();
    expect(kinds, contains('EDA_RECOVERED'));
    expect(kinds, isNot(contains('EDA_STEP_CONFIRMED')));
    expect(pipe.baseline!.edaMean, b0);
  });

  test('v0.8.1: GSR at the ADC floor is never accepted', () async {
    final pipe = await settled();
    for (var t = 0; t < 200; t++) {
      pipe.add(hr: 71, eda: 49.9, acc: .004);
    }
    expect(pipe.edaHoldSeconds, 200);
    expect(pipe.popLog().map((e) => e.kind), contains('EDA_SATURATED'));
  });

  test('v0.8.1: GSR step at the end of the baseline FAILS the baseline', () async {
    final model = await LiveNoveltyModel.load();
    final pipe = LiveNoveltyPipeline(model)..startBaseline();
    var t = 0;
    while (pipe.stabilizing) {
      pipe.add(hr: 70, eda: 21.0 + (t % 3) * .05, acc: .004);
      t++;
    }
    for (var i = 0; i < model.baselineSeconds + 120; i++) {
      pipe.add(hr: 70 + (i % 5).toDouble(),
          eda: (i < 280 ? 21.0 : 44.0) + (i % 3) * .05, acc: .004);
    }
    expect(pipe.baseline, isNull);
    expect(pipe.baselineFailure, 'eda_step');
    expect(pipe.collecting, isFalse);
  });

  test('v0.8.1: event log CSV keeps ESP32 t_ms and E-codes', () {
    final log = EventLog();
    log.add('BASELINE_START', deviceTms: 345000);
    log.add('EDA_STEP_CONFIRMED', detail: '19.9 -> 44.9 uS', deviceTms: 894100);
    final csv = log.toCsv().split('\n');
    expect(csv.first, EventLog.csvHeader);
    expect(csv[2], endsWith(',894100,EDA_STEP_CONFIRMED,"19.9 -> 44.9 uS"'));
    expect(EventLog.deviceCodes['BASELINE_FAIL'], 5);
  });
}
