import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart';

/// Exact portable inference of a scikit-learn IsolationForest trained on
/// synthetic (not clinical) 7-day A/B feature windows.
/// Output is a NOVELTY SCORE, never a probability of an emotion or behavior.
class NoveltyDecision {
  const NoveltyDecision({
    required this.score,
    required this.threshold,
    required this.hrZ,
    required this.edaZ,
    required this.accZ,
    required this.activityContext,
  });
  final double score;
  final double threshold;
  final double hrZ;
  final double edaZ;
  final double accZ;
  final String activityContext;
  bool get isNovel => score > threshold;
}

class PersonalizedNoveltyModels {
  PersonalizedNoveltyModels._(this._models);
  final Map<String, _Forest> _models;
  bool hasModel(String profile) => _models.containsKey(profile);
  static Future<PersonalizedNoveltyModels> load() async {
    final src = await rootBundle.loadString('assets/models/ab_personalized_isolation_forest.json');
    return fromJsonString(src);
  }
  static PersonalizedNoveltyModels fromJsonString(String src) {
    final obj = jsonDecode(src) as Map<String, dynamic>;
    if (obj['format_version'] != 1 || obj['training_data'] != 'SYNTHETIC_ONLY') {
      throw const FormatException('지원하지 않는 모델 포맷');
    }
    final fields = List<String>.from(obj['features'] as List);
    if (fields.join(',') != 'hr_bpm,eda_tonic_us,acc_rms_g') {
      throw const FormatException('학습 입력과 BLE 입력 형식이 일치하지 않습니다');
    }
    final profiles = obj['profiles'] as Map<String, dynamic>;
    if (profiles.length != 2 || !profiles.containsKey('A') || !profiles.containsKey('B')) {
      throw const FormatException('모델은 A/B 개인용만 허용합니다');
    }
    return PersonalizedNoveltyModels._({
      for (final p in ['A','B']) p:_Forest.fromJson(profiles[p] as Map<String,dynamic>),
    });
  }
  NoveltyDecision? evaluate({
    required String profile, required String context,
    required double hrBpm, required double edaUs, required double accRmsG,
  }) {
    final forest = _models[profile];
    if (forest == null || ![hrBpm,edaUs,accRmsG].every((v)=>v.isFinite)) return null;
    return forest.score(context, [hrBpm,edaUs,accRmsG]);
  }
}

class _Forest {
  _Forest({required this.maxSamples,required this.threshold,
    required this.stats,required this.trees});
  final int maxSamples;
  final double threshold;
  final Map<String,_Stats> stats;
  final List<List<List<num>>> trees;

  factory _Forest.fromJson(Map<String,dynamic> obj) {
    final contexts = obj['stats'] as Map<String,dynamic>;
    return _Forest(
      maxSamples:(obj['max_samples'] as num).toInt(),
      threshold:(obj['threshold'] as num).toDouble(),
      stats:{for (final e in contexts.entries) e.key:_Stats.fromJson(e.value as Map<String,dynamic>)},
      trees:[for (final tree in obj['trees'] as List)
        [for (final node in tree as List) List<num>.from(node as List)]],
    );
  }

  /// Sklearn's _average_path_length approximation, not harmonic sum.
  static double _averagePath(int n) {
    if (n<=1) return 0.0;
    if (n==2) return 1.0;
    return 2.0*(log(n-1)+0.5772156649015329)-2.0*(n-1)/n;
  }
  NoveltyDecision? score(String context,List<double> raw) {
    final ref = stats[context];
    if (ref==null) return null;
    final x=List<double>.generate(3,(i)=>(raw[i]-ref.mean[i])/ref.std[i]);
    double pathSum=0;
    for (final tree in trees) {
      var index=0;
      var depth=0;
      while(tree[index][0].toInt()>=0) {
        final node=tree[index];
        final feature=node[0].toInt();
        index=x[feature]<=node[1].toDouble()?node[2].toInt():node[3].toInt();
        depth++;
        if (depth>maxSamples+2) throw StateError('invalid tree');
      }
      pathSum+=depth+_averagePath(tree[index][4].toInt());
    }
    final value=pow(2,-(pathSum/trees.length)/_averagePath(maxSamples)).toDouble();
    return NoveltyDecision(score:value,threshold:threshold,
      hrZ:x[0],edaZ:x[1],accZ:x[2],activityContext:context);
  }
}
class _Stats {
  const _Stats(this.mean,this.std);
  final List<double> mean;
  final List<double> std;
  factory _Stats.fromJson(Map<String,dynamic> obj) => _Stats(
    [for (final v in obj['mean'] as List) (v as num).toDouble()],
    [for (final v in obj['std'] as List) (v as num).toDouble()]);
}
