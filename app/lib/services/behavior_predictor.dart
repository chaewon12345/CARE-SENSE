import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart';
import 'live_novelty_pipeline.dart';

/// 5-minute-ahead challenging-behaviour PREDICTION DEMO.
///
/// Exact Dart port of tools/predict_model/predict_features.py + gb_proba().
/// Trained ONLY on invented (synthetic) behaviour labels: the model can only
/// rediscover the generator's precursor rule. It is a pipeline demonstration,
/// not a validated predictor, and must never be presented as one.
class BehaviorPredictionModel {
  BehaviorPredictionModel._(this.init, this.learningRate, this.trees, this.threshold,
      this.persist, this.cooldownS, this.hist, this.minOk8, this.activeAccG, this.horizonS);
  final double init;
  final double learningRate;
  final List<List<List<num>>> trees;
  final double threshold;
  final int persist;
  final int cooldownS;
  final int hist;
  final int minOk8;
  final double activeAccG;
  final int horizonS;

  static const assetPath = 'assets/models/behavior_prediction_demo_SYNTHETIC.json';
  static Future<BehaviorPredictionModel> load() async =>
      fromJsonString(await rootBundle.loadString(assetPath));

  static BehaviorPredictionModel fromJsonString(String src) {
    final o = jsonDecode(src) as Map<String, dynamic>;
    if (o['kind'] != 'behavior_prediction_demo' || o['training_data'] != 'SYNTHETIC_LABELS_ONLY') {
      throw const FormatException('지원하지 않는 예측 모델 포맷');
    }
    return BehaviorPredictionModel._(
      (o['init'] as num).toDouble(),
      (o['learning_rate'] as num).toDouble(),
      [for (final t in o['trees'] as List) [for (final n in t as List) List<num>.from(n as List)]],
      (o['threshold'] as num).toDouble(),
      (o['persist'] as num).toInt(),
      (o['cooldown_s'] as num).toInt(),
      (o['hist'] as num).toInt(),
      (o['min_ok_8'] as num).toInt(),
      (o['active_acc_g'] as num).toDouble(),
      (o['horizon_s'] as num).toInt(),
    );
  }

  double proba(List<double> x) {
    var raw = init;
    for (final nodes in trees) {
      var i = 0;
      while (nodes[i][0].toInt() >= 0) {
        final n = nodes[i];
        i = x[n[0].toInt()] <= n[1].toDouble() ? n[2].toInt() : n[3].toInt();
      }
      raw += learningRate * nodes[i][4].toDouble();
    }
    return 1.0 / (1.0 + exp(-raw));
  }
}

class _H {
  const _H(this.ok, this.f, this.acc);
  final bool ok;
  final List<double>? f;
  final double? acc;
}

class BehaviorPrediction {
  const BehaviorPrediction({this.probability, required this.alert, required this.streak});
  final double? probability; // null = not enough history / quality
  final bool alert;          // new alert (persist + cooldown satisfied)
  final int streak;
}

class BehaviorPredictor {
  BehaviorPredictor(this.model);
  final BehaviorPredictionModel model;
  final List<_H> _h = [];
  int _streak = 0;
  int _windowsSinceAlert = 1 << 30;
  BehaviorPrediction? last;

  void reset() {
    _h.clear();
    _streak = 0;
    last = null;
  }

  /// Feed every live window result (also the held ones), in order.
  BehaviorPrediction add(LiveWindowResult r) =>
      addRaw(r.status, r.features, r.accMean);

  BehaviorPrediction addRaw(String status, List<double>? f, double? acc) {
    _windowsSinceAlert++;
    final x = addHistory(status, f, acc);
    if (x == null) {
      _streak = 0;
      return last = BehaviorPrediction(probability: null, alert: false, streak: 0);
    }
    final p = model.proba(x);
    _streak = p >= model.threshold ? _streak + 1 : 0;
    final cooldownWindows = model.cooldownS ~/ 15;
    final alert = _streak >= model.persist && _windowsSinceAlert >= cooldownWindows;
    if (alert) _windowsSinceAlert = 0;
    return last = BehaviorPrediction(probability: p, alert: alert, streak: _streak);
  }

  /// Returns the 10 features (predict_features.FEATURES) or null.
  List<double>? addHistory(String status, List<double>? f, double? acc) {
    _h.add(_H(status == 'ok', f, acc));
    if (_h.length > model.hist) _h.removeAt(0);
    if (!_h.last.ok) return null;
    final last8 = _h.sublist(max(0, _h.length - 8));
    final ok8 = <(int, List<double>)>[
      for (var i = 0; i < last8.length; i++) if (last8[i].ok) (i, last8[i].f!)
    ];
    if (ok8.length < model.minOk8) return null;
    final okAll = <(int, List<double>)>[
      for (var i = 0; i < _h.length; i++) if (_h[i].ok) (i, _h[i].f!)
    ];
    final cur = _h.last.f!;
    final ok4 = [for (final e in _h.sublist(max(0, _h.length - 4))) if (e.ok) e.f!];
    final accs = [for (final e in _h) if (e.acc != null) e.acc!];
    final eda4 = okAll.length >= 8
        ? _slope([for (final p in okAll) (p.$1, p.$2[1])])
        : _slope([for (final p in ok8) (p.$1, p.$2[1])]);
    return [
      cur[0], cur[1], cur[2],
      _mean([for (final v in ok4) v[0]]), _mean([for (final v in ok4) v[1]]),
      _slope([for (final p in ok8) (p.$1, p.$2[0])]),
      _slope([for (final p in ok8) (p.$1, p.$2[1])]),
      eda4,
      log(_mean(accs) + 0.01) / ln10,
      accs.where((a) => a > model.activeAccG).length / accs.length,
    ];
  }

  static double _mean(List<double> v) {
    double s = 0;
    for (final x in v) {
      s += x;
    }
    return s / v.length;
  }

  static double _slope(List<(int, double)> pairs) {
    if (pairs.length < 3) return 0.0;
    final mx = _mean([for (final p in pairs) p.$1.toDouble()]);
    final my = _mean([for (final p in pairs) p.$2]);
    double sxy = 0, sxx = 0;
    for (final p in pairs) {
      sxy += (p.$1 - mx) * (p.$2 - my);
      sxx += (p.$1 - mx) * (p.$1 - mx);
    }
    return sxx > 0 ? sxy / sxx : 0.0;
  }
}
