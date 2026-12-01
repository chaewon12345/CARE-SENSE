import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../models/check_event.dart';
import '../models/sensor_reading.dart';
import '../services/ble_sensor.dart';
import '../services/change_detector.dart';
import '../services/day8_replay.dart';
import '../services/event_log.dart';
import '../services/live_novelty_pipeline.dart';
import '../services/behavior_predictor.dart';
import '../services/personalized_novelty_model.dart';
import '../services/synthetic_week_profiles.dart';

enum InputMode { demo, ble }

/// One app, two SAFE and deliberately separate pipelines:
/// DEMO: real ML inference from wholly synthetic day1-7 A/B models + day8 replay.
/// BLE: actual sensor parsing + (v0.7) LIVE population Isolation Forest that
///      scores 30 s windows RELATIVE to the wearer's own 5-minute baseline.
///      Falls back to the exploratory z-rule when the live model is not ready.
/// The A/B per-person synthetic models are still NEVER applied to BLE data.
class CareController extends ChangeNotifier {
  CareController() {
    _bleSub=ble.readings.listen(_handleReading);
    _freshnessTimer=Timer.periodic(const Duration(seconds:1),(_){
      if (mode==InputMode.ble) notifyListeners();
    });
    unawaited(_loadLiveModel());
  }
  LiveNoveltyPipeline? live;
  String? liveModelError;
  /// v0.8.1 event log (baseline / alert / GSR quality) with ESP32 t_ms.
  final EventLog eventLog=EventLog();
  /// Also write `E<code>` to the ESP32 so the code appears in the serial log.
  bool mirrorEventsToDevice=true;
  bool _liveWasWaiting=false;
  String? _liveFailLogged;
  void setMirrorEventsToDevice(bool v){mirrorEventsToDevice=v;notifyListeners();}
  void clearEventLog(){eventLog.clear();notifyListeners();}
  String exportEventLogCsv()=>eventLog.toCsv();
  void _log(String kind,{String detail='',SensorReading? reading}){
    eventLog.add(kind,detail:detail,deviceTms:reading?.deviceTms);
    final code=EventLog.deviceCodes[kind];
    if(code!=null&&mode==InputMode.ble&&mirrorEventsToDevice&&ble.canWrite){
      unawaited(ble.sendCommand('E$code'));
    }
  }
  /// Drains the live pipeline's GSR log and records baseline success/failure.
  void _drainLive(SensorReading reading){
    final l=live;
    if(l==null)return;
    for(final e in l.popLog()){
      _log(e.kind,detail:e.detail,reading:reading);
    }
    final waiting=l.baseline==null&&l.collecting;
    if(_liveWasWaiting&&!waiting){
      final b=l.baseline;
      if(b!=null){
        _log('BASELINE_OK',reading:reading,detail:'HR ${b.hrMean.toStringAsFixed(1)}±${b.hrStd.toStringAsFixed(1)} bpm, '
          'EDA ${b.edaMean.toStringAsFixed(2)} uS, ACC ${b.accMedian.toStringAsFixed(3)} g'
          '${l.stabTimedOut?' (안정화 10분 초과 후 시작)':''}');
      }else if(l.baselineFailure!=null&&_liveFailLogged!=l.baselineFailure){
        _liveFailLogged=l.baselineFailure;
        _log('BASELINE_FAIL',reading:reading,detail:l.baselineFailure!);
      }
    }
    _liveWasWaiting=waiting;
  }
  DateTime? _lastLiveAlertAt;
  bool get liveModelReady => live != null;
  bool get liveBaselineReady => live?.baseline != null;
  LiveWindowResult? get liveResult => live?.last;
  /// 5-minute-ahead prediction DEMO (synthetic labels only).
  BehaviorPredictor? predictor;
  BehaviorPrediction? get prediction => predictor?.last;
  Future<void> _loadLiveModel() async {
    try {
      live=LiveNoveltyPipeline(await LiveNoveltyModel.load());
    } catch (e) {
      liveModelError='실측 AI 모델을 읽지 못했습니다: $e';
    }
    try {
      predictor=BehaviorPredictor(await BehaviorPredictionModel.load());
    } catch (_) {
      predictor=null; // optional demo
    }
    notifyListeners();
  }
  final BleSensor ble=BleSensor();
  final ChangeDetector detector=ChangeDetector();
  final List<SensorReading> history=[];
  final List<CheckEvent> events=[];
  StreamSubscription<SensorReading>? _bleSub;
  Timer? _demoTimer;
  Timer? _freshnessTimer;
  PersonalizedNoveltyModels? _models;
  Day8Replay? _replay;
  List<ReplayFrame> _frames=[];
  int _cursor=0;
  int _consecutiveNovel=0;
  int? _lastAlertReplayIndex;
  int? _lastSeq;
  int droppedPackets=0;
  InputMode mode=InputMode.ble;
  String selectedDemoProfile='A';
  String? modelLoadError;
  bool loadingReplay=false;
  bool demoPlaying=false;
  String replayClock='--:--:--';
  String replayContext='study';
  bool replayHasScriptedChange=false;
  NoveltyDecision? noveltyDecision;
  bool get modelReady => _models!=null && _replay!=null;
  bool get isDemoComparator=>mode==InputMode.demo&&selectedDemoProfile=='C';
  bool get hasPersonalModel=>mode==InputMode.demo&&_models?.hasModel(selectedDemoProfile)==true;
  int get replayTotal=>_frames.length;
  int get replayCursor=>_cursor;
  int get consecutiveNovel=>_consecutiveNovel;
  SensorReading? current;
  ChangeAssessment? assessment;
  bool calibrating=false;
  int calibrationGoal=30;
  int pageIndex=0;
  DateTime? lastReceived;
  bool get hasRecentData=>mode==InputMode.demo
      ? current!=null
      : ble.connected&&lastReceived!=null&&DateTime.now().difference(lastReceived!)<const Duration(seconds:5);
  bool get receivingSyntheticBle =>mode==InputMode.ble&&hasRecentData&&current?.synthetic==true;

  void selectPage(int index) {pageIndex=index;notifyListeners();}

  Future<void> startDemo({String profileId='A'}) async {
    if (!['A','B','C'].contains(profileId)) return;
    _demoTimer?.cancel();
    demoPlaying=false;
    if (mode!=InputMode.demo) {unawaited(ble.disconnect());}
    mode=InputMode.demo;
    selectedDemoProfile=profileId;
    _resetForSource();
    final ref=SyntheticWeekProfiles.study[profileId]!;
    detector.loadSyntheticWeekBaseline(
      hrMean:ref['hrMean']!,hrStd:ref['hrStd']!,
      edaMean:ref['edaMean']!,edaStd:ref['edaStd']!,moveP90:ref['moveP90']!);
    loadingReplay=true;
    modelLoadError=null;
    notifyListeners();
    try {
      _models??=await PersonalizedNoveltyModels.load();
      _replay??=await Day8Replay.load();
      // The user might have switched back to BLE while assets were loading.
      if (mode!=InputMode.demo || selectedDemoProfile!=profileId) return;
      _frames=_replay!.frames(profileId);
      _cursor=_replay!.jumpIndex(profileId);
      _startReplayTimer();
    } catch (e) {
      modelLoadError='모델/리플레이 파일을 읽지 못했습니다: $e';
    } finally {
      loadingReplay=false;
      notifyListeners();
    }
  }

  void _startReplayTimer(){
    _demoTimer?.cancel();
    demoPlaying=true;
    // 1 real second = 15 seconds of synthetic feature-window time.
    _demoTimer=Timer.periodic(const Duration(seconds:1),(_)=>_playNext());
    _playNext();
  }
  void pauseReplay(){
    _demoTimer?.cancel();demoPlaying=false;notifyListeners();
  }
  void resumeReplay(){
    if(mode!=InputMode.demo||_frames.isEmpty||demoPlaying) return;
    _startReplayTimer();
  }
  void jumpToEvent(){
    if(mode!=InputMode.demo||_replay==null) return;
    _cursor=_replay!.jumpIndex(selectedDemoProfile);
    _consecutiveNovel=0;
    _lastAlertReplayIndex=null;
    noveltyDecision=null;
    assessment=null;
    history.clear();
    events.clear();
    _startReplayTimer();
  }
  void replayFromStart(){
    if(mode!=InputMode.demo||_frames.isEmpty) return;
    _cursor=0;
    _consecutiveNovel=0;
    _lastAlertReplayIndex=null;
    noveltyDecision=null;
    assessment=null;
    history.clear();
    events.clear();
    _startReplayTimer();
  }
  // Compatibility for the v0.4 demonstration button.
  void triggerDemoEvent()=>jumpToEvent();

  void _playNext(){
    if(mode!=InputMode.demo||_cursor>=_frames.length){
      pauseReplay();return;
    }
    final frame=_frames[_cursor++];
    replayClock=frame.clock;
    replayContext=frame.context;
    replayHasScriptedChange=frame.scriptedShift;
    _handleReading(frame.asSensorReading());
  }

  void useBle(){
    _demoTimer?.cancel();
    demoPlaying=false;
    mode=InputMode.ble;
    _frames=[];
    _resetForSource();
    notifyListeners();
  }
  void _resetForSource(){
    current=null;assessment=null;history.clear();events.clear();
    droppedPackets=0;_lastSeq=null;lastReceived=null;calibrating=false;
    noveltyDecision=null;_consecutiveNovel=0;_lastAlertReplayIndex=null;
    replayClock='--:--:--';replayHasScriptedChange=false;
    detector.startCalibration();
    live?.baseline=null;live?.collecting=false;live?.gap();live?.last=null;predictor?.reset();
    _lastLiveAlertAt=null;_liveWasWaiting=false;_liveFailLogged=null;
  }
  void resetLiveCalibration(){
    if(mode!=InputMode.ble)return;
    detector.startCalibration();
    live?.baseline=null;live?.collecting=false;live?.gap();live?.last=null;predictor?.reset();
    _liveWasWaiting=false;
    _log('BASELINE_RESET',reading:current);
    calibrating=false;assessment=null;history.clear();current=null;
    events.clear();notifyListeners();
  }

  void startCalibration({bool longSession=false}){
    if(mode!=InputMode.ble) return; // Demo uses precomputed seven-day training, never overwrite.
    detector.startCalibration();
    calibrationGoal=longSession?300:30;
    // The live AI baseline always needs 300 one-second readings (5 minutes).
    live?.startBaseline();
    predictor?.reset();
    _liveWasWaiting=live!=null;_liveFailLogged=null;
    _log('BASELINE_START',reading:current,detail:live!=null
      ?'1단계 착용 안정화(최소 ${live!.model.stabMinS}초) → 5분 AI 기준선':'규칙 기준선 $calibrationGoal초');
    calibrating=true;assessment=null;
    notifyListeners();
  }

  void _handleReading(SensorReading reading){
    if(mode==InputMode.demo&&reading.source!=ReadingSource.demo)return;
    if(mode==InputMode.ble&&reading.source!=ReadingSource.ble)return;
    if(reading.seq!=null){
      if(_lastSeq!=null&&reading.seq!<=_lastSeq!) return;
      if(_lastSeq!=null&&reading.seq!>_lastSeq!+1) droppedPackets+=reading.seq!-_lastSeq!-1;
      _lastSeq=reading.seq;
    }
    if(mode==InputMode.ble&&lastReceived!=null&&
       DateTime.now().difference(lastReceived!)>const Duration(seconds:10)){
      // Rule baseline restarts (legacy); live AI baseline is kept, windows restart.
      _log('STREAM_GAP',reading:reading,detail:'${DateTime.now().difference(lastReceived!).inSeconds}초 동안 데이터 없음');
      detector.startCalibration();assessment=null;history.clear();
      live?.gap();
      predictor?.reset();
      if(live?.collecting!=true) calibrating=false;
    }
    if(reading.event==1||reading.event==2){
      _log('DEVICE_MARKER',reading:reading,detail:reading.event==1?'BOOT 버튼(event=1)':'앱 마커 E2(event=2)');
    }
    current=reading;
    lastReceived=DateTime.now();
    history.add(reading);
    if(history.length>180) history.removeAt(0);
    if(mode==InputMode.demo){
      _assessSyntheticReplay(reading);
    } else if(calibrating){
      final complete=detector.addCalibrationSample(reading,requiredSamples:calibrationGoal);
      final wasStab=live?.stabilizing==true;
      live?.addReading(reading);
      if(wasStab&&live?.stabilizing==false){
        _log('STABILIZED',reading:reading,detail:live!.stabTimedOut
          ?'10분 안에 GSR이 안정되지 않아 기준선 측정을 그대로 시작':'GSR 안정 · 5분 기준선 시작');
      }
      _drainLive(reading);
      final liveDone=live==null||!live!.collecting;
      final ruleDone=complete||detector.baseline!=null;
      // With the live model the 5-minute AI baseline decides the end;
      // without it, the legacy rule baseline does.
      if(live!=null ? liveDone : ruleDone) calibrating=false;
      // v0.8.1: a FAILED AI baseline must not leave the legacy rule baseline
      // (built from the same bad 5 minutes) running and showing "완료".
      if(live!=null&&liveDone&&live!.baseline==null){
        detector.startCalibration();assessment=null;
      }
    } else if(liveBaselineReady){
      // The simulated A/B models are NEVER used for a real BLE device.
      noveltyDecision=null;
      final r=live!.addReading(reading);
      _drainLive(reading);
      if(r!=null){
        _applyLiveResult(r,reading);
        final pr=predictor?.add(r);
        if(pr!=null&&pr.alert){
          _log('ALERT_PREDICT',reading:reading,detail:'p=${pr.probability!.toStringAsFixed(3)} '
            '(기준 ${predictor!.model.threshold.toStringAsFixed(3)}), streak ${pr.streak}');
          events.insert(0,CheckEvent(time:reading.timestamp,title:'예측 데모 · 5분 내 행동 가능성',
            reason:'가상 라벨로 학습한 예측 데모 확률 ${(pr.probability!*100).toStringAsFixed(0)}% '
              '(기준 ${(predictor!.model.threshold*100).toStringAsFixed(0)}%). 실제 예측 성능은 검증되지 않았습니다.'));
        }
      }
    } else {
      noveltyDecision=null;
      assessment=detector.assess(reading);
      if(assessment!=null&&detector.consumeNewAlert(assessment!)){
        _log('ALERT_RULE',reading:reading,detail:assessment!.reason);
        events.insert(0,CheckEvent(time:reading.timestamp,title:'생체신호 변화 · 상태 확인 요청',
          reason:'BLE · 탐색적 개인 기준선 규칙: ${assessment!.reason}'));
      }
    }
    notifyListeners();
  }

  void _assessSyntheticReplay(SensorReading reading){
    if(isDemoComparator){
      // C has signal visualization but no trained model or automated alert.
      noveltyDecision=null;assessment=null;_consecutiveNovel=0;return;
    }
    if(!reading.hrValid||!reading.edaValid||!reading.accValid||
        reading.hrBpm==null||reading.edaUs==null||reading.movementG==null){
      noveltyDecision=null;_consecutiveNovel=0;
      assessment=const ChangeAssessment(level:ChangeLevel.insufficient,
        reason:'합성 센서 신호 누락 · 판별을 보류합니다',hrZ:null,edaZ:null,
        sustainedSeconds:0,activityHigh:false);
      return;
    }
    final prediction=_models?.evaluate(profile:selectedDemoProfile,context:replayContext,
      hrBpm:reading.hrBpm!,edaUs:reading.edaUs!,accRmsG:reading.movementG!);
    noveltyDecision=prediction;
    if(prediction==null){
      assessment=const ChangeAssessment(level:ChangeLevel.insufficient,
        reason:'학습된 개인 모델을 불러오는 중',hrZ:null,edaZ:null,
        sustainedSeconds:0,activityHigh:false);
      return;
    }
    final active=replayContext=='active_play';
    _consecutiveNovel=prediction.isNovel?_consecutiveNovel+1:0;
    final sustained=_consecutiveNovel*15;
    final checked=prediction.isNovel&&_consecutiveNovel>=3&&!active;
    final level=checked?ChangeLevel.check:
      prediction.isNovel?ChangeLevel.observing:ChangeLevel.normal;
    final reason=checked
      ? '합성 신호가 45초 이상 개인 학습 패턴에서 벗어났어요. 보호자가 상태를 확인해 주세요.'
      : prediction.isNovel
        ? (active?'활동 중의 신호 변화 · 움직임 영향을 먼저 확인하세요':'합성 8일 차 신호가 평소 패턴에서 벗어났어요')
        : '개인별 7일 학습 패턴과 비슷한 합성 신호';
    assessment=ChangeAssessment(level:level,reason:reason,
      hrZ:prediction.hrZ,edaZ:prediction.edaZ,
      sustainedSeconds:sustained,activityHigh:active);
    // Cooldown of 20 synthetic minutes (80 feature frames), not notification spam.
    if(checked && (_lastAlertReplayIndex==null||_cursor-_lastAlertReplayIndex!>=80)){
      _lastAlertReplayIndex=_cursor;
      events.insert(0,CheckEvent(time:reading.timestamp,title:'합성 신호 변화 · 보호자 확인 요청',
        reason:'A/B 7일 학습 Isolation Forest 점수 ${prediction.score.toStringAsFixed(3)} '
          '(개인 임계값 ${prediction.threshold.toStringAsFixed(3)}). 실제 행동 예측 결과가 아닙니다.'));
    }
  }

  void _applyLiveResult(LiveWindowResult r,SensorReading reading){
    final b=live!.baseline!;
    final hrZ=r.features?[0];
    final edaZ=r.features?[1];
    if(r.level==LiveLevel.insufficient){
      assessment=ChangeAssessment(level:ChangeLevel.insufficient,
        reason:'실측 AI 판정 보류 · ${r.statusKo}',hrZ:null,edaZ:null,
        sustainedSeconds:0,activityHigh:false);
      return;
    }
    final level=switch(r.level){
      LiveLevel.check=>ChangeLevel.check,
      LiveLevel.observing=>ChangeLevel.observing,
      _=>ChangeLevel.normal,
    };
    final reason=switch(r.level){
      LiveLevel.check=>'5분 기준선 대비 신호 변화가 45초 이상 이어져요. 보호자가 상태를 확인해 주세요.',
      LiveLevel.observing=>r.active
        ? '활동 중의 신호 변화 · 움직임 영향을 먼저 확인하세요'
        : '기준선과 다른 신호 · 지속되는지 관찰 중 (${r.streak}/${live!.model.persistWindows})',
      _=>'5분 기준선과 비슷한 신호',
    };
    assessment=ChangeAssessment(level:level,reason:reason,hrZ:hrZ,edaZ:edaZ,
      sustainedSeconds:r.level==LiveLevel.normal?0:r.streak*15,activityHigh:r.active);
    final now=DateTime.now();
    if(r.level==LiveLevel.check&&(_lastLiveAlertAt==null||
        now.difference(_lastLiveAlertAt!)>=const Duration(minutes:5))){
      _lastLiveAlertAt=now;
      _log('ALERT_LIVE',reading:reading,detail:'score ${r.score!.toStringAsFixed(3)} (thr ${r.threshold!.toStringAsFixed(3)}), '
        'hr_z ${hrZ!.toStringAsFixed(2)}, eda_log_ratio ${edaZ!.toStringAsFixed(2)}, '
        'baseline EDA ${b.edaMean.toStringAsFixed(2)} uS');
      events.insert(0,CheckEvent(time:reading.timestamp,title:'생체신호 변화 · 보호자 확인 요청',
        reason:'실측 AI(합성 데이터 학습 Isolation Forest) 점수 ${r.score!.toStringAsFixed(3)} '
          '(임계값 ${r.threshold!.toStringAsFixed(3)}) · HR ${b.hrMean.toStringAsFixed(0)}→기준 대비 z ${hrZ!.toStringAsFixed(1)}, '
          'EDA 비율 ×${exp(edaZ!).toStringAsFixed(2)}. 실제 행동 예측이 아닙니다.'));
    }
  }

  void acknowledge(CheckEvent event){event.acknowledgedAt=DateTime.now();notifyListeners();}
  void setObservation(CheckEvent event,String observation){event.observation=observation;notifyListeners();}
  void clearEvents(){events.clear();notifyListeners();}
  @override
  void dispose(){
    _demoTimer?.cancel();_freshnessTimer?.cancel();_bleSub?.cancel();ble.dispose();super.dispose();
  }
}
