import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/personalized_novelty_model.dart';
import 'package:care_sense/services/day8_replay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('model is trained on A/B ONLY, never comparison child C', () async {
    final models = await PersonalizedNoveltyModels.load();
    expect(models.hasModel('A'), isTrue);
    expect(models.hasModel('B'), isTrue);
    expect(models.hasModel('C'), isFalse);
    expect(models.evaluate(profile:'C',context:'study',hrBpm:100,edaUs:2,accRmsG:.1), isNull);
  });
  test('Dart isolation forest scores match scikit-learn at 1e-9 accuracy', () async {
    final models = await PersonalizedNoveltyModels.load();
    final src=await rootBundle.loadString('assets/models/parity_probe_cases.json');
    final probes=jsonDecode(src) as List;
    expect(probes.length,greaterThanOrEqualTo(4));
    for(final p in probes){
      final raw=List<num>.from(p['raw'] as List);
      final result=models.evaluate(
        profile:p['person'] as String,
        context:p['context'] as String,
        hrBpm:raw[0].toDouble(),edaUs:raw[1].toDouble(),accRmsG:raw[2].toDouble());
      expect(result,isNotNull);
      expect(result!.score,closeTo((p['expected_score'] as num).toDouble(),1e-9));
      expect(result.threshold,closeTo((p['threshold'] as num).toDouble(),1e-9));
    }
  });
  test('8th-day replay keeps 1440 samples per person and C in comparison only', () async {
    final replay=await Day8Replay.load();
    for(final p in ['A','B','C']){
      expect(replay.frames(p).length,1440);
      expect(replay.frames(p).any((x)=>x.scriptedShift),isTrue);
      expect(replay.jumpIndex(p),greaterThan(0));
    }
    final missing = replay.frames('B').where((x)=>!x.valid).length;
    expect(missing,4);
  });
}
