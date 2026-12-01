import 'dart:convert';
import 'package:flutter/services.dart';
import '../models/sensor_reading.dart';
import 'synthetic_gsr_adc.dart';

class ReplayFrame {
  ReplayFrame(this.data,this.context);
  final List<dynamic> data;
  final String context;
  double get minute => (data[0] as num).toDouble();
  bool get valid => (data[5] as num).toInt()==1;
  bool get scriptedShift => (data[6] as num).toInt()==1;

  /// Simulated 12-bit raw GSR (not a sensor calibration). New replay files
  /// store this at index 7; legacy replays synthesize the same value.
  int? get syntheticGsrRaw {
    if (!valid) return null;
    if (data.length >= 8 && data[7] is num) return (data[7] as num).toInt();
    return SyntheticGsrAdc.fromEda(
      (data[3] as num).toDouble(),
      tick: (minute * 4).round(),
    );
  }
  DateTime get timestamp => DateTime(2026,11,8).add(Duration(seconds:(minute*60).round()));
  String get clock {
    final total=(minute*60).round();
    final h=(total ~/3600).toString().padLeft(2,'0');
    final m=((total%3600)~/60).toString().padLeft(2,'0');
    final s=(total%60).toString().padLeft(2,'0');
    return '$h:$m:$s';
  }
  SensorReading asSensorReading() => SensorReading(
    timestamp:timestamp,
    hrBpm:valid?(data[2] as num).toDouble():null,
    edaUs:valid?(data[3] as num).toDouble():null,
    gsrRaw:syntheticGsrRaw,
    accRmsG:valid?(data[4] as num).toDouble():null,
    hrValid:valid,edaValid:valid,accValid:valid,
    source:ReadingSource.demo,synthetic:true,
  );
}
class Day8Replay {
  Day8Replay._(this._profiles);
  final Map<String,List<ReplayFrame>> _profiles;
  List<ReplayFrame> frames(String profile) => _profiles[profile]??const [];
  int jumpIndex(String profile) {
    final data=frames(profile);
    final event=data.indexWhere((r)=>r.scriptedShift);
    return event<0?0:(event-8).clamp(0,data.length-1);
  }
  static Future<Day8Replay> load() async {
    final s=await rootBundle.loadString('assets/replay/day8_three_profiles.json');
    return fromJsonString(s);
  }
  static Day8Replay fromJsonString(String s) {
    final obj=jsonDecode(s) as Map<String,dynamic>;
    if (obj['synthetic']!=true) throw const FormatException('실측자료 리플레이는 별도 구현 필요');
    final ctx=List<String>.from(obj['contexts'] as List);
    final raw=obj['profiles'] as Map<String,dynamic>;
    return Day8Replay._({for (final person in ['A','B','C'])
      person:[for(final items in raw[person] as List)
        ReplayFrame(List<dynamic>.from(items as List),ctx[(items[1] as num).toInt()])]});
  }
}
