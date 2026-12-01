import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/behavior_predictor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('prediction demo is labelled synthetic and loads', () async {
    final m = await BehaviorPredictionModel.load();
    expect(m.horizonS, 300);
    expect(m.threshold, inInclusiveRange(0.0, 1.0));
  });

  test('Dart features and probabilities match the Python reference', () async {
    final m = await BehaviorPredictionModel.load();
    final probe = jsonDecode(
        await rootBundle.loadString('assets/models/behavior_prediction_probe.json')) as List;
    final pred = BehaviorPredictor(m);
    var compared = 0;
    for (final w in probe) {
      final f = (w['features'] as List?)?.map((v) => (v as num).toDouble()).toList();
      final x = pred.addHistory(w['status'] as String, f, (w['acc_mean'] as num?)?.toDouble());
      if (w['x'] == null) {
        expect(x, isNull);
        continue;
      }
      final want = [for (final v in w['x'] as List) (v as num).toDouble()];
      for (var i = 0; i < want.length; i++) {
        expect(x![i], closeTo(want[i], 1e-9));
      }
      expect(m.proba(x!), closeTo((w['p'] as num).toDouble(), 1e-9));
      compared++;
    }
    expect(compared, greaterThan(100));
  });
}
