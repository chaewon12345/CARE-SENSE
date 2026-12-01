import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart';
import '../models/sensor_reading.dart';

/// LIVE (ESP32 BLE) novelty pipeline.
///
/// Exact Dart port of tools/live_model/live_features.py (LivePipeline).
/// 1 Hz readings -> 5-minute personal baseline -> 30 s windows every 15 s
/// -> 3 baseline-relative features -> population Isolation Forest score.
///
/// The model was trained ONLY on synthetic data of fictional children whose
/// sensor noise was modelled on the HW3 bench test. The score is a novelty
/// score against the wearer's own baseline, NOT a probability of a behaviour.
class LiveNoveltyModel {
  LiveNoveltyModel._({
    required this.maxSamples,
    required this.threshold,
    required this.trees,
    required this.baselineSeconds,
    required this.minBaseline,
    required this.window,
    required this.hop,
    required this.minWindow,
    required this.hrStdFloor,
    required this.edaContactMinUs,
    required this.edaSaturatedUs,
    required this.activeAccG,
    required this.persistWindows,
    required this.trainWindows,
    required this.stabMinS,
    required this.stabMaxS,
    required this.stabSpan,
    required this.stabMinContact,
    required this.stabMaxDrift,
    required this.baseMaxTrend,
    required this.spikeRefN,
    required this.spikeRatio,
    required this.spikeMaxRun,
    required this.winMaxArtifact,
    required this.stepConfirmS,
    required this.baseMaxArtifact,
    required this.offResetS,
  });

  final int maxSamples;
  final double threshold;
  final List<List<List<num>>> trees;
  final int baselineSeconds;
  final List<int> minBaseline; // hr, eda, acc
  final int window;
  final int hop;
  final List<int> minWindow; // hr, eda, acc
  final double hrStdFloor;
  final double edaContactMinUs;
  final double edaSaturatedUs;
  final double activeAccG;
  final int persistWindows;
  final int trainWindows;
  // v0.7.1 — electrode settling, baseline drift, finger-motion GSR artifacts
  final int stabMinS;
  final int stabMaxS;
  final int stabSpan;
  final int stabMinContact;
  final double stabMaxDrift;
  final double baseMaxTrend;
  final int spikeRefN;
  final double spikeRatio;
  final int spikeMaxRun;
  final int winMaxArtifact;
  // v0.8.1 — GSR step (sweat/electrode) vs. real response, see live_features.py
  final int stepConfirmS;
  final int baseMaxArtifact;
  final int offResetS;

  static const assetPath = 'assets/models/live_population_isolation_forest.json';

  static Future<LiveNoveltyModel> load() async =>
      fromJsonString(await rootBundle.loadString(assetPath));

  static LiveNoveltyModel fromJsonString(String src) {
    final o = jsonDecode(src) as Map<String, dynamic>;
    if (o['format_version'] != 2 || o['kind'] != 'live_population' ||
        o['training_data'] != 'SYNTHETIC_ONLY') {
      throw const FormatException('지원하지 않는 실측 모델 포맷');
    }
    final f = List<String>.from(o['features'] as List);
    if (f.join(',') != 'hr_z,eda_log_ratio,acc_log10') {
      throw const FormatException('실측 모델 특징 순서가 앱과 다릅니다');
    }
    final p = o['pipeline'] as Map<String, dynamic>;
    List<int> ints(String k) => [for (final v in p[k] as List) (v as num).toInt()];
    double d(String k) => (p[k] as num).toDouble();
    return LiveNoveltyModel._(
      maxSamples: (o['max_samples'] as num).toInt(),
      threshold: (o['threshold'] as num).toDouble(),
      trees: [
        for (final t in o['trees'] as List)
          [for (final n in t as List) List<num>.from(n as List)]
      ],
      baselineSeconds: (p['baseline_seconds'] as num).toInt(),
      minBaseline: ints('min_baseline'),
      window: (p['window'] as num).toInt(),
      hop: (p['hop'] as num).toInt(),
      minWindow: ints('min_window'),
      hrStdFloor: d('hr_std_floor'),
      edaContactMinUs: d('eda_contact_min_us'),
      edaSaturatedUs: d('eda_saturated_us'),
      activeAccG: d('active_acc_g'),
      persistWindows: (p['persist_windows'] as num).toInt(),
      trainWindows: (o['train_windows'] as num?)?.toInt() ?? 0,
      stabMinS: (p['stab_min_s'] as num).toInt(),
      stabMaxS: (p['stab_max_s'] as num).toInt(),
      stabSpan: (p['stab_span'] as num).toInt(),
      stabMinContact: (p['stab_min_contact'] as num).toInt(),
      stabMaxDrift: d('stab_max_drift'),
      baseMaxTrend: d('base_max_trend'),
      spikeRefN: (p['spike_ref_n'] as num).toInt(),
      spikeRatio: d('spike_ratio'),
      spikeMaxRun: (p['spike_max_run'] as num).toInt(),
      winMaxArtifact: (p['win_max_artifact'] as num).toInt(),
      stepConfirmS: (p['step_confirm_s'] as num?)?.toInt() ?? 60,
      baseMaxArtifact: (p['base_max_artifact'] as num?)?.toInt() ?? 30,
      offResetS: (p['off_reset_s'] as num?)?.toInt() ?? 10,
    );
  }

  static double _avgPath(int n) {
    if (n <= 1) return 0.0;
    if (n == 2) return 1.0;
    return 2.0 * (log(n - 1) + 0.5772156649015329) - 2.0 * (n - 1) / n;
  }

  double score(List<double> x) {
    double total = 0;
    for (final nodes in trees) {
      var i = 0;
      var depth = 0;
      while (nodes[i][0].toInt() >= 0) {
        final n = nodes[i];
        i = x[n[0].toInt()] <= n[1].toDouble() ? n[2].toInt() : n[3].toInt();
        depth++;
        if (depth > maxSamples + 2) throw StateError('invalid tree');
      }
      total += depth + _avgPath(nodes[i][4].toInt());
    }
    return pow(2.0, -(total / trees.length) / _avgPath(maxSamples)).toDouble();
  }
}

class LiveBaseline {
  const LiveBaseline({required this.hrMean, required this.hrStd,
    required this.edaMean, required this.accMedian, required this.createdAt});
  final double hrMean;
  final double hrStd;
  final double edaMean;
  final double accMedian;
  final DateTime createdAt;
}

enum LiveLevel { insufficient, normal, observing, check }

class LiveWindowResult {
  const LiveWindowResult({required this.status, required this.level,
    this.features, this.score, this.threshold, this.accMean,
    this.streak = 0, this.active = false});
  /// ok | hr_insufficient | eda_insufficient | eda_saturated | acc_insufficient
  final String status;
  final LiveLevel level;
  final List<double>? features; // hr_z, eda_log_ratio, acc_log10
  final double? score;
  final double? threshold;
  final double? accMean;
  final int streak;
  final bool active;
  bool get novel => score != null && threshold != null && score! > threshold!;

  String get statusKo => switch (status) {
        'ok' => '판정 가능',
        'hr_insufficient' => '심박(IBI) 유효 데이터 부족',
        'eda_insufficient' => 'GSR 접촉/유효 데이터 부족',
        'eda_saturated' => 'GSR 측정 범위 포화(ADC 0 근처)',
        'acc_insufficient' => '움직임 센서 데이터 부족',
        'eda_unstable' => '기준선 동안 GSR이 계속 변함(착용 안정화 부족)',
        'eda_artifact' => 'GSR 손가락 움직임 잡음',
        'eda_step_hold' => 'GSR 급등 · 원래대로 내려오는지 확인 중(최대 60초)',
        'eda_step' => '기준선 중 GSR이 급등한 뒤 내려오지 않음(땀/전극 접촉 변화)',
        'active_motion' => '활동 중 · 심박 측정 보류(알림 보류)',
        _ => status,
      };
}

/// One entry of the pipeline's event log (drained by the controller).
class LiveLogEntry {
  const LiveLogEntry(this.kind, this.detail);
  /// EDA_JUMP | EDA_SATURATED | EDA_RECOVERED | EDA_STEP_CONFIRMED | EDA_REANCHOR
  final String kind;
  final String detail;
}

class _R {
  const _R(this.hr, this.eda, this.acc, [this.art = false]);
  final double? hr;
  final double? eda;
  final double? acc;
  final bool art; // GSR value rejected as finger-motion artifact
}

class LiveNoveltyPipeline {
  LiveNoveltyPipeline(this.model);
  final LiveNoveltyModel model;

  LiveBaseline? baseline;
  String? baselineFailure; // last failed reason
  bool collecting = false;
  final List<_R> _baseBuf = [];
  final List<_R> _buf = [];
  int _since = 0;
  int streak = 0;
  LiveWindowResult? last;

  // v0.7.1 stabilisation stage (before the 5-minute baseline)
  bool stabilizing = false;
  bool stabTimedOut = false;
  int stabSeconds = 0;
  final List<double?> _stab = [];
  final List<double> _accEda = [];
  int _rejRun = 0;
  int rejectedEda = 0; // total GSR seconds rejected as artifacts (UI)

  // v0.8.1 step hold: a > 50 % jump is held until it comes back (transient,
  // e.g. deep breath) or is still there after stepConfirmS (sweat/electrode
  // step -> EDA reference re-anchored, no alarm). Mirrors live_features.py.
  final List<double> _rejVals = [];
  double _rejPeak = 0;
  bool _satLogged = false;
  bool _baseStep = false;
  int _baseDefer = 0;
  int _offRun = 0;
  final List<LiveLogEntry> _log = [];
  /// True while a GSR jump is being held (UI: "확인 중").
  bool get edaHolding => _rejRun > 0;
  int get edaHoldSeconds => _rejRun;

  /// Returns and clears the pipeline event log.
  List<LiveLogEntry> popLog() {
    final out = List<LiveLogEntry>.of(_log);
    _log.clear();
    return out;
  }

  /// Current GSR drift over the last stabilisation span, or null if not enough data.
  double? get stabDrift {
    final v = [for (final x in _stab) if (x != null) x];
    if (v.length < 40) return null;
    return (mean(v.sublist(v.length - 20)) - mean(v.sublist(0, 20))).abs() / mean(v);
  }

  int get baselineCount => _baseBuf.length;
  int get baselineValidHr => _baseBuf.where((r) => r.hr != null).length;
  int get baselineValidEda => _baseBuf.where((r) => _edaOk(r.eda)).length;

  void startBaseline() {
    baseline = null;
    baselineFailure = null;
    collecting = true;
    stabilizing = true;
    stabTimedOut = false;
    stabSeconds = 0;
    _stab.clear();
    _accEda.clear();
    _clearHold();
    rejectedEda = 0;
    _baseStep = false;
    _baseDefer = 0;
    _offRun = 0;
    _baseBuf.clear();
    gap();
    last = null;
  }

  /// Stream gap (>10 s without data): keep baseline, restart windows.
  void gap() {
    _buf.clear();
    _since = 0;
    streak = 0;
  }

  bool _edaOk(double? x) => x != null && x >= model.edaContactMinUs;

  /// Convert an app reading into the exact pipeline inputs.
  LiveWindowResult? addReading(SensorReading r) => add(
        hr: r.hrValid ? r.hrBpm : null,
        eda: r.edaValid ? r.edaUs : null,
        acc: r.accValid ? r.accRmsG : null,
      );

  /// Returns a result when a 15 s hop completes, otherwise null.
  LiveWindowResult? add({double? hr, double? eda, double? acc}) {
    if (baseline == null && !collecting) return null;
    final (e, rej) = _spikeFilter(_finite(eda));
    if (rej) rejectedEda++;
    final r = _R(_finite(hr), e, _finite(acc), rej);
    if (baseline == null && stabilizing) {
      stabSeconds++;
      _stab.add(_edaOk(e) ? e : null);
      if (_stab.length > model.stabSpan) _stab.removeAt(0);
      if (stabSeconds >= model.stabMinS && _stableNow()) {
        stabilizing = false;
      } else if (stabSeconds >= model.stabMaxS) {
        stabilizing = false;
        stabTimedOut = true;
      }
      return null;
    }
    if (baseline == null) {
      if (_baseBuf.length < model.baselineSeconds) _baseBuf.add(r);
      // v0.8.1: never close the baseline in the middle of a held GSR jump.
      if (_baseBuf.length >= model.baselineSeconds && _rejRun > 0 &&
          !_baseStep && _baseDefer < model.stepConfirmS) {
        _baseDefer++;
        return null;
      }
      if (_baseBuf.length >= model.baselineSeconds) {
        _finishBaseline();
      }
      return null;
    }
    _buf.add(r);
    if (_buf.length > model.window) _buf.removeAt(0);
    _since++;
    if (_buf.length < model.window || _since < model.hop) return null;
    _since = 0;
    return last = _evaluate();
  }

  static double? _finite(double? v) => v != null && v.isFinite ? v : null;

  /// Holds sudden GSR jumps until they come back (transient) or are confirmed
  /// as a step artifact (re-anchor). Mirrors LivePipeline.spike_filter().
  (double?, bool) _spikeFilter(double? eda) {
    if (!_edaOk(eda)) {
      _offRun++;
      if (_offRun == model.offResetS) {
        _accEda.clear();
        _clearHold();
      }
      return (eda, false);
    }
    _offRun = 0;
    final x = eda!;
    if (_accEda.length >= 5) {
      final ref = median(_accEda);
      final sat = x >= model.edaSaturatedUs;
      final rel = (x - ref).abs() / ref;
      if (sat || rel > model.spikeRatio) {
        _rejRun++;
        _rejPeak = max(_rejPeak, (x - ref) / ref);
        if (_rejRun == 1 && x > ref) {
          _log.add(LiveLogEntry('EDA_JUMP', '${ref.toStringAsFixed(2)} -> ${x.toStringAsFixed(2)} uS'));
        }
        if (sat && !_satLogged) {
          _satLogged = true;
          _log.add(LiveLogEntry('EDA_SATURATED', '${x.toStringAsFixed(2)} uS (ADC floor)'));
        }
        if (!sat) {
          _rejVals.add(x);
          if (_rejVals.length > model.spikeRefN) _rejVals.removeAt(0);
        }
        if (_rejRun < model.stepConfirmS || sat || _rejVals.length < 5) {
          return (null, true);
        }
        final level = median(_rejVals);
        _log.add(LiveLogEntry('EDA_STEP_CONFIRMED',
            '${ref.toStringAsFixed(2)} -> ${level.toStringAsFixed(2)} uS, not back after $_rejRun s'));
        _reanchor(ref, level);
        _accEda.clear(); // accept the new level
      } else if (_rejRun > 0 && _rejPeak > 0) {
        _log.add(LiveLogEntry('EDA_RECOVERED',
            'back after $_rejRun s, peak ${_rejPeak >= 0 ? '+' : ''}${(_rejPeak * 100).toStringAsFixed(0)} %'));
      }
    }
    _clearHold();
    _accEda.add(x);
    if (_accEda.length > model.spikeRefN) _accEda.removeAt(0);
    return (x, false);
  }

  void _clearHold() {
    _rejRun = 0;
    _rejVals.clear();
    _rejPeak = 0;
    _satLogged = false;
  }

  void _reanchor(double ref, double level) {
    final b = baseline;
    if (b != null) {
      final now = b.edaMean * level / ref;
      _log.add(LiveLogEntry('EDA_REANCHOR',
          'baseline EDA ${b.edaMean.toStringAsFixed(2)} -> ${now.toStringAsFixed(2)} uS'));
      baseline = LiveBaseline(hrMean: b.hrMean, hrStd: b.hrStd, edaMean: now,
          accMedian: b.accMedian, createdAt: b.createdAt);
    } else if (!stabilizing) {
      _baseStep = true;
    }
  }

  bool _stableNow() {
    if (_stab.length < model.stabSpan) return false;
    final v = [for (final x in _stab) if (x != null) x];
    if (v.length < model.stabMinContact) return false;
    return (mean(v.sublist(v.length - 20)) - mean(v.sublist(0, 20))).abs() / mean(v) <=
        model.stabMaxDrift;
  }

  void _finishBaseline() {
    collecting = false;
    final step = _baseStep;
    final artifacts = _baseBuf.where((r) => r.art).length;
    _baseStep = false;
    _baseDefer = 0;
    final hr = [for (final r in _baseBuf) if (r.hr != null) r.hr!];
    final eda = [for (final r in _baseBuf) if (_edaOk(r.eda)) r.eda!];
    final acc = [for (final r in _baseBuf) if (r.acc != null) r.acc!];
    _baseBuf.clear();
    String? why;
    if (step) {
      why = 'eda_step';
    } else if (artifacts > model.baseMaxArtifact) {
      why = 'eda_artifact';
    } else if (hr.length < model.minBaseline[0]) {
      why = 'hr_insufficient';
    } else if (eda.length < model.minBaseline[1]) {
      why = 'eda_insufficient';
    } else if (acc.length < model.minBaseline[2]) {
      why = 'acc_insufficient';
    } else if (eda.where((x) => x >= model.edaSaturatedUs).length / eda.length > 0.5) {
      why = 'eda_saturated';
    } else {
      final n = eda.length;
      final a = mean(eda.sublist(0, min(60, n)));
      final b2 = mean(eda.sublist(max(0, n - 60)));
      if ((b2 - a).abs() / mean(eda) > model.baseMaxTrend) why = 'eda_unstable';
    }
    if (why != null) {
      baselineFailure = why;
      return;
    }
    baseline = LiveBaseline(
      hrMean: median(hr), hrStd: max(std(hr), model.hrStdFloor),
      edaMean: mean(eda), accMedian: median(acc), createdAt: DateTime.now());
  }

  LiveWindowResult _evaluate() {
    final b = baseline!;
    final hr = [for (final r in _buf) if (r.hr != null) r.hr!];
    final eda = [for (final r in _buf) if (_edaOk(r.eda)) r.eda!];
    final acc = [for (final r in _buf) if (r.acc != null) r.acc!];
    LiveWindowResult hold(String s, double? accMean) {
      streak = 0;
      return LiveWindowResult(status: s, level: LiveLevel.insufficient, accMean: accMean);
    }
    if (acc.length < model.minWindow[2]) return hold('acc_insufficient', null);
    final accMean = mean(acc);
    if (_buf.where((r) => r.art).length >= model.winMaxArtifact) {
      return hold(_rejRun > model.spikeMaxRun ? 'eda_step_hold' : 'eda_artifact', accMean);
    }
    if (hr.length < model.minWindow[0]) {
      return hold(accMean > model.activeAccG ? 'active_motion' : 'hr_insufficient', accMean);
    }
    if (eda.length < model.minWindow[1]) return hold('eda_insufficient', accMean);
    if (eda.where((x) => x >= model.edaSaturatedUs).length / eda.length > 0.5) {
      return hold('eda_saturated', accMean);
    }
    final f = <double>[
      (median(hr) - b.hrMean) / b.hrStd,
      log(mean(eda) / b.edaMean),
      log(accMean + 0.01) / ln10,
    ];
    final s = model.score(f);
    final novel = s > model.threshold;
    streak = novel ? streak + 1 : 0;
    final active = accMean > model.activeAccG;
    final level = novel && streak >= model.persistWindows && !active
        ? LiveLevel.check
        : (novel ? LiveLevel.observing : LiveLevel.normal);
    return LiveWindowResult(status: 'ok', level: level, features: f, score: s,
        threshold: model.threshold, accMean: accMean, streak: streak, active: active);
  }

  // Same arithmetic order as the Python reference.
  static double mean(List<double> v) {
    double s = 0;
    for (final x in v) {
      s += x;
    }
    return s / v.length;
  }

  static double std(List<double> v) {
    final m = mean(v);
    double s = 0;
    for (final x in v) {
      s += (x - m) * (x - m);
    }
    return sqrt(s / v.length);
  }

  static double median(List<double> v) {
    final s = List<double>.of(v)..sort();
    final n = s.length;
    return n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2.0;
  }
}
