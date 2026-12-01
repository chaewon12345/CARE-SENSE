
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../models/check_event.dart';
import '../models/sensor_reading.dart';
import '../services/change_detector.dart';
import '../services/synthetic_week_profiles.dart';
import '../services/firmware_v01_protocol.dart';
import '../services/live_novelty_pipeline.dart';
import '../state/care_controller.dart';
import '../widgets/signal_chart.dart';
import '../widgets/value_tile.dart';

const _ink = Color(0xff203A35);
const _muted = Color(0xff71847B);
const _teal = Color(0xff397F74);
const _orange = Color(0xffC78240);
const _purple = Color(0xff7764B0);

class CareShell extends StatefulWidget {
  const CareShell({super.key, required this.controller});

  final CareController controller;

  @override
  State<CareShell> createState() => _CareShellState();
}

class _CareShellState extends State<CareShell> {
  final TextEditingController _serviceUuid =
      TextEditingController(text: firmwareServiceUuid);
  final TextEditingController _notifyUuid =
      TextEditingController(text: firmwareNotifyUuid);
  final TextEditingController _writeUuid =
      TextEditingController(text: firmwareWriteUuid);

  final TextEditingController _gsrSlope = TextEditingController();
  final TextEditingController _gsrOffset = TextEditingController();

  @override
  void dispose() {
    _gsrSlope.dispose();
    _gsrOffset.dispose();
    _serviceUuid.dispose();
    _notifyUuid.dispose();
    _writeUuid.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;

    return AnimatedBuilder(
      animation: Listenable.merge([c, c.ble]),
      builder: (context, _) {
        final pages = [
          _home(c),
          _signals(c),
          _events(c),
          _settings(c),
        ];

        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 74,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'CARE:SENSE',
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.1,
                  ),
                ),
                Text(
                  '아이의 신호를 함께 살펴요',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Colors.blueGrey.shade500,
                  ),
                ),
              ],
            ),
            actions: [
              Container(
                margin: const EdgeInsets.only(right: 16),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: c.mode == InputMode.demo
                      ? const Color(0xffFCE9D2)
                      : const Color(0xffDDECE7),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  c.mode == InputMode.demo
                      ? 'DEMO · ${c.selectedDemoProfile} · ${c.hasPersonalModel ? 'ML' : '비교'}'
                      : (c.receivingSyntheticBle
                          ? 'BLE · TEST'
                          : (c.hasRecentData ? 'BLE · 수신' : 'BLE 대기')),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                ),
              ),
            ],
          ),
          body: SafeArea(child: pages[c.pageIndex]),
          bottomNavigationBar: NavigationBar(
            selectedIndex: c.pageIndex,
            onDestinationSelected: c.selectPage,
            height: 72,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                selectedIcon: Icon(Icons.home_rounded),
                label: '홈',
              ),
              NavigationDestination(
                icon: Icon(Icons.show_chart_outlined),
                selectedIcon: Icon(Icons.show_chart),
                label: '신호',
              ),
              NavigationDestination(
                icon: Icon(Icons.notifications_none),
                selectedIcon: Icon(Icons.notifications),
                label: '기록',
              ),
              NavigationDestination(
                icon: Icon(Icons.tune_outlined),
                selectedIcon: Icon(Icons.tune),
                label: '연결',
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _page(List<Widget> children) => ListView(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 30),
        children: children,
      );

  Widget _section(String title, {String? subtitle}) => Padding(
        padding: const EdgeInsets.only(bottom: 12, top: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: _ink,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
            ],
          ],
        ),
      );

  Widget _panel({required Widget child, Color bg = Colors.white}) =>
      Container(
        padding: const EdgeInsets.all(17),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xffE3EAE5)),
        ),
        child: child,
      );

  String _num(double? n, [int precision = 0]) =>
      n == null ? '--' : n.toStringAsFixed(precision);

  String _contextKo(String c) => switch (c) {
        'quiet' => '안정',
        'study' => '학습',
        'transition' => '이동',
        'active_play' => '활동·놀이',
        _ => c,
      };

  Widget _home(CareController c) {
    final a = c.hasRecentData ? c.assessment : null;
    final b = c.detector.baseline;
    final state = a?.level ?? ChangeLevel.baselineNeeded;

    final label = c.isDemoComparator
        ? '비자폐 비교군 · 신호 관찰'
        : c.mode == InputMode.ble && !c.hasRecentData
            ? 'ESP32 연결 대기 중'
            : switch (state) {
                ChangeLevel.normal => '평소와 비슷한 신호',
                ChangeLevel.observing => '변화 관찰 중',
                ChangeLevel.check => '보호자 확인 권장',
                ChangeLevel.insufficient => '신호 품질 확인',
                ChangeLevel.baselineNeeded => '개인 기준선 미설정',
              };

    final accent = switch (state) {
      ChangeLevel.check => const Color(0xffBB6F3C),
      ChangeLevel.observing => _orange,
      ChangeLevel.normal => _teal,
      _ => _muted,
    };

    return _page([
      _panel(
        bg: const Color(0xffE6F1ED),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.shield_outlined, color: _teal, size: 18),
                SizedBox(width: 7),
                Text(
                  '보호자 지원 모니터링',
                  style: TextStyle(
                    color: _teal,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              label,
              style: TextStyle(
                color: accent,
                fontSize: 25,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              c.mode == InputMode.ble && !c.hasRecentData
                  ? '연결 탭에서 ESP32를 검색하고 연결해 주세요. 수신이 없으면 분석하지 않습니다.'
                  : (c.isDemoComparator
                      ? 'C는 7일 가상 기준선을 표시만 하는 비교군이며, 자동 알림과 행동 판정은 실행하지 않습니다.'
                      : (a?.reason ?? '편안한 상태에서 기준선을 먼저 설정해 주세요.')),
              style: const TextStyle(
                color: Color(0xff59716A),
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 12),
            if (c.receivingSyntheticBle)
              const Text(
                'BLE로 수신한 시험·합성 데이터입니다. 실제 측정 결과가 아닙니다.',
                style: TextStyle(fontSize: 11, color: Color(0xffAA643C)),
              ),
            const Text(
              '의료적 진단이나 이상행동 확정이 아닌 비임상 신호 변화 관찰 기능입니다.',
              style: TextStyle(fontSize: 11, color: Color(0xff668177)),
            ),
          ],
        ),
      ),
      const SizedBox(height: 13),
      Row(
        children: [
          Expanded(
            child: ValueTile(
              label: '심박수',
              icon: Icons.favorite_outline,
              value: c.hasRecentData && c.current?.hrValid == true
                  ? _num(c.current?.hrBpm)
                  : '--',
              unit: 'bpm',
              tint: const Color(0xffCF7770),
              subtext: 'PPG 추정치',
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ValueTile(
              label: '피부전도도',
              icon: Icons.water_drop_outlined,
              value: c.hasRecentData && c.current?.edaValid == true
                  ? _num(c.current?.edaUs, 2)
                  : '--',
              unit: 'µS',
              tint: _purple,
              subtext: c.mode == InputMode.demo
                  ? '합성 GSR ADC ${c.current?.gsrRaw ?? "--"} · 실측 아님'
                  : (c.ble.gsrDebug.latestRaw != null && c.ble.gsrCalibration == null
                      ? '원시 GSR ADC: ${c.ble.gsrDebug.latestRaw} · 보정 전'
                      : 'EDA / GSR'),
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: ValueTile(
              label: '움직임',
              icon: Icons.directions_run,
              value: c.hasRecentData && c.current?.accValid == true
                  ? _num(c.current?.movementG, 3)
                  : '--',
              unit: 'g',
              tint: _teal,
              subtext: '동적 가속도 RMS',
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ValueTile(
              label: '기준선',
              icon: Icons.insights_outlined,
              value: b == null && !(c.mode == InputMode.ble && c.liveBaselineReady)
                  ? '없음'
                  : '설정됨',
              unit: '',
              tint: _orange,
              subtext: b?.demo == true
                  ? '7일 합성 · ${c.selectedDemoProfile}'
                  : (c.mode == InputMode.ble && c.liveBaselineReady
                      ? '5분 AI 기준선 (실측)'
                      : '착용 실측 기준선'),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      _panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  '개인 기준선',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                Builder(builder: (_) {
                  // v0.8.1: with the live AI model the AI baseline alone decides
                  // the state; a failed AI baseline is shown as failed, not "완료".
                  final bleLive = c.mode == InputMode.ble && c.liveModelReady;
                  final failed = bleLive && !c.calibrating && !c.liveBaselineReady &&
                      c.live?.baselineFailure != null;
                  final done = bleLive
                      ? c.liveBaselineReady
                      : (b != null || (c.mode == InputMode.ble && c.liveBaselineReady));
                  return Text(
                    c.calibrating && c.mode == InputMode.ble
                        ? '측정 중'
                        : failed ? '실패 · 다시 측정' : (done ? '완료' : '미완료'),
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: failed ? const Color(0xffAD554C) : _teal,
                    ),
                  );
                }),
              ],
            ),
            const SizedBox(height: 10),
            if (c.mode == InputMode.ble && c.calibrating && c.live?.stabilizing == true) ...[
              Text(
                '1단계 · 착용 안정화 ${c.live!.stabSeconds}초 (최소 ${c.live!.model.stabMinS}초)'
                '${c.live!.stabDrift == null ? ' · GSR 접촉 확인 중' : ' · GSR 변화 ${(c.live!.stabDrift! * 100).toStringAsFixed(1)}% (5% 이하면 시작)'}',
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: min(1.0, c.live!.stabSeconds / c.live!.model.stabMinS),
                color: _orange,
              ),
              const SizedBox(height: 4),
              const Text(
                '전극을 손가락 지문 부분 가운데에 끼우고 손을 책상 위에 편하게 올려 두세요. '
                'GSR 값이 안정되면 자동으로 5분 기준선 측정이 시작돼요.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
              const SizedBox(height: 10),
            ] else if (c.mode == InputMode.ble && c.calibrating && c.live?.collecting == true) ...[
              Text(
                '2단계 · AI 기준선 ${c.live!.baselineCount} / ${c.live!.model.baselineSeconds}초 · '
                '유효 심박 ${c.live!.baselineValidHr} · GSR ${c.live!.baselineValidEda}',
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: min(1.0, c.live!.baselineCount / c.live!.model.baselineSeconds),
                color: _teal,
              ),
              const SizedBox(height: 4),
              const Text(
                '손을 움직이지 말고 편안히 5분 있어 주세요. 끝나면 실측 AI 판정이 시작돼요.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
              const SizedBox(height: 10),
            ] else if (c.mode == InputMode.ble && c.liveBaselineReady) ...[
              Text(
                'AI 기준선 · HR ${c.live!.baseline!.hrMean.toStringAsFixed(1)} bpm (±${c.live!.baseline!.hrStd.toStringAsFixed(1)}) · '
                'EDA ${c.live!.baseline!.edaMean.toStringAsFixed(2)} µS · ACC ${c.live!.baseline!.accMedian.toStringAsFixed(3)} g',
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 6),
            ] else if (b != null) ...[
              Text(
                'HR ${b.hrMean.toStringAsFixed(1)} bpm · EDA ${b.edaMean.toStringAsFixed(2)} µS',
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 6),
            ] else if (c.calibrating) ...[
              Text(
                '${c.detector.calibrationCount} / ${c.calibrationGoal}개 유효한 샘플 수집',
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: min(
                  1.0,
                  c.detector.calibrationCount / c.calibrationGoal,
                ),
                color: _teal,
              ),
              const SizedBox(height: 10),
            ] else ...[
              const Text(
                '앉아서 안정적으로 측정한 개인 신호를 기준으로 삼아요.',
                style: TextStyle(fontSize: 12, color: _muted),
              ),
              if (c.mode == InputMode.ble && c.live?.baselineFailure != null)
                Text(
                  '이전 AI 기준선 실패: ${LiveWindowResult(status: c.live!.baselineFailure!, level: LiveLevel.insufficient).statusKo} · 센서 착용을 확인하고 다시 측정해 주세요.',
                  style: const TextStyle(fontSize: 11, color: Color(0xffAD554C)),
                ),
              const SizedBox(height: 10),
            ],
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: c.mode == InputMode.ble && c.hasRecentData
                    ? () => c.startCalibration(longSession: true)
                    : null,
                icon: const Icon(Icons.timer_outlined),
                label: Text(
                  c.mode == InputMode.demo
                      ? '7일 합성 기준선 로드 완료'
                      : (c.calibrating
                          ? '측정 다시 시작'
                          : (c.liveModelReady
                              ? '5분 AI 기준선 측정'
                              : '5분 기준선 측정')),
                ),
              ),
            ),
            const SizedBox(height: 5),
            const Text(
              '실제 적용을 위한 기준선은 여러 날·상황에서 추가 수집 및 검증이 필요해요.',
              style: TextStyle(fontSize: 11, color: _muted),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      if (c.mode == InputMode.ble) ...[
        _liveModelPanel(c),
        const SizedBox(height: 12),
        _eventLogPanel(c),
        const SizedBox(height: 12),
        if (c.predictor != null && c.liveBaselineReady) ...[
          _predictionPanel(c),
          const SizedBox(height: 12),
        ],
      ],
      if (c.mode == InputMode.demo)
        _panel(
          bg: const Color(0xffFFF1E7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '8일 차 리플레이 · 가상 아동 ${c.selectedDemoProfile}',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '합성 데이터 시계 ${c.replayClock} · ${_contextKo(c.replayContext)} · 15초/프레임',
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 9),
              Text(
                c.loadingReplay
                    ? '개인 모델과 리플레이를 불러오는 중'
                    : c.modelLoadError ??
                        (c.isDemoComparator
                            ? 'C는 비교용으로만 관찰합니다. 모델을 학습하거나 판별하지 않습니다.'
                            : 'A/B 실제 Isolation Forest 모델을 앱에서 직접 실행하고 있어요.'),
                style: const TextStyle(fontSize: 12, color: _ink),
              ),
              const SizedBox(height: 10),
              if (c.hasPersonalModel && c.noveltyDecision != null) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      '개인화 이상치 점수',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    Text(
                      '${c.noveltyDecision!.score.toStringAsFixed(3)} / 임계값 ${c.noveltyDecision!.threshold.toStringAsFixed(3)}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: (c.noveltyDecision!.score / .85)
                      .clamp(0.0, 1.0)
                      .toDouble(),
                  minHeight: 9,
                  color: c.noveltyDecision!.isNovel ? _orange : _teal,
                ),
                const SizedBox(height: 5),
                Text(
                  c.noveltyDecision!.isNovel
                      ? '학습 분포에서 벗어난 신호 · 연속 ${c.consecutiveNovel}개 창'
                      : 'A/B 각자의 학습 분포와 비슷한 신호',
                  style: const TextStyle(fontSize: 11, color: _muted),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: c.modelReady ? c.jumpToEvent : null,
                    icon: const Icon(Icons.fast_forward),
                    label: const Text('변화 전 구간으로 이동'),
                  ),
                  OutlinedButton.icon(
                    onPressed: c.modelReady ? c.replayFromStart : null,
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('8일 차 처음부터'),
                  ),
                  OutlinedButton.icon(
                    onPressed:
                        c.demoPlaying ? c.pauseReplay : c.resumeReplay,
                    icon: Icon(
                      c.demoPlaying ? Icons.pause : Icons.play_arrow,
                    ),
                    label: Text(c.demoPlaying ? '일시정지' : '재생'),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              const Text(
                '시연 이벤트는 실험자가 합성한 변화입니다. 점수는 자해·분노·멜트다운 확률이 아닙니다.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
            ],
          ),
        ),
      if (c.events.isNotEmpty && !c.events.first.acknowledged) ...[
        const SizedBox(height: 12),
        _panel(
          bg: const Color(0xffFFF2E1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '확인되지 않은 알림이 있어요',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              const Text(
                '아동 상태를 직접 확인한 뒤 확인 버튼을 눌러 주세요.',
                style: TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => c.acknowledge(c.events.first),
                icon: const Icon(Icons.done),
                label: const Text('보호자 확인 완료'),
              ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 20),
      const Text(
        '주의: 이 시제품은 의료·응급 장비가 아니며 안전 감시를 대체하지 않습니다.',
        style: TextStyle(color: _muted, fontSize: 11),
      ),
    ]);
  }

  Widget _predictionPanel(CareController c) {
    final p = c.prediction;
    final m = c.predictor!.model;
    final prob = p?.probability;
    final high = prob != null && prob >= m.threshold;
    return _panel(
      bg: const Color(0xffF6F0E8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '5분 내 이상행동 예측 · 데모',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            prob == null
                ? '최근 2~4분 신호가 충분히 모이면 예측해요 (활동 중·센서 잡음 구간은 예측 안 함)'
                : '${(prob * 100).toStringAsFixed(0)}% · 기준 ${(m.threshold * 100).toStringAsFixed(0)}%'
                    '${high ? ' · 기준 초과 ${p!.streak}/${m.persist}' : ''}',
            style: TextStyle(
              fontSize: prob == null ? 12 : 20,
              fontWeight: prob == null ? FontWeight.w400 : FontWeight.w900,
              color: high ? _orange : _ink,
            ),
          ),
          if (prob != null) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: prob.clamp(0.0, 1.0).toDouble(),
              minHeight: 9,
              color: high ? _orange : _teal,
            ),
          ],
          const SizedBox(height: 6),
          const Text(
            '임의로 만든(가상) 이상행동 기록으로 학습한 데모입니다. 실제 아동의 행동을 예측한다는 근거는 없으며, '
            '가상 데이터에서도 전조가 있는 경우의 약 3분의 1만 미리 알렸습니다.',
            style: TextStyle(fontSize: 11, color: _muted),
          ),
        ],
      ),
    );
  }

  /// v0.8.1 event log: baseline / alerts / GSR quality with ESP32 t_ms.
  Widget _eventLogPanel(CareController c) {
    final entries = c.eventLog.entries.reversed.take(8).toList();
    final hold = c.live?.edaHolding == true;
    String hhmmss(DateTime t) =>
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}';
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('이벤트 기록 (${c.eventLog.entries.length})',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              Row(mainAxisSize: MainAxisSize.min, children: [
                TextButton(
                  onPressed: c.eventLog.entries.isEmpty
                      ? null
                      : () async {
                          await Clipboard.setData(ClipboardData(text: c.exportEventLogCsv()));
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                              content: Text('이벤트 기록 CSV를 클립보드에 복사했어요')));
                        },
                  child: const Text('CSV 복사'),
                ),
                TextButton(
                  onPressed: c.eventLog.entries.isEmpty ? null : c.clearEventLog,
                  child: const Text('지우기'),
                ),
              ]),
            ],
          ),
          if (hold)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'GSR 급등 확인 중 ${c.live!.edaHoldSeconds} / ${c.live!.model.stepConfirmS}초 · '
                '내려오면 실제 반응, 안 내려오면 땀·전극 변화로 보고 기준을 다시 맞춰요 (알림 보류)',
                style: const TextStyle(fontSize: 11, color: _orange),
              ),
            ),
          if (entries.isEmpty)
            const Text('기준선 측정을 시작하면 여기에 기록돼요. BOOT 버튼 마커도 함께 남아요.',
                style: TextStyle(fontSize: 12, color: _muted))
          else
            for (final e in entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '${hhmmss(e.time)}${e.deviceTms == null ? '' : ' · t=${(e.deviceTms! / 1000).toStringAsFixed(1)}s'}'
                  ' · ${e.kind}${e.detail.isEmpty ? '' : ' · ${e.detail}'}',
                  style: const TextStyle(fontSize: 11, color: _ink),
                ),
              ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: c.mirrorEventsToDevice,
            onChanged: c.setMirrorEventsToDevice,
            title: const Text('ESP32 시리얼 로그에도 E코드 남기기', style: TextStyle(fontSize: 12)),
            subtitle: Text(
              c.ble.canWrite ? 'event 열: 3 기준선 시작 · 4 성공 · 5 실패 · 6 실측 알림 · 7 예측 알림 · 8 GSR 급등 · 9 급등 확정 · 10 회복 · 11 포화'
                  : 'Write 특성이 없어 앱 기록만 남아요',
              style: const TextStyle(fontSize: 10, color: _muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _liveModelPanel(CareController c) {
    final r = c.liveResult;
    final m = c.live?.model;
    return _panel(
      bg: const Color(0xffEEF0FA),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '실측 AI 모델 · Isolation Forest',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            c.liveModelError ??
                (m == null
                    ? '모델을 불러오는 중'
                    : !c.liveBaselineReady
                        ? '5분 AI 기준선을 측정하면 30초 창마다(15초 간격) 판정합니다. 지금은 기존 규칙 기반 판정만 사용돼요.'
                        : r == null
                            ? '첫 30초 창을 모으는 중'
                            : r.status == 'ok'
                                ? '기준선 대비 점수를 앱에서 직접 계산 중'
                                : '판정 보류 · ${r.statusKo}'),
            style: const TextStyle(fontSize: 12, color: _ink),
          ),
          if (r != null && r.score != null && m != null) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('이상치 점수', style: TextStyle(fontWeight: FontWeight.w800)),
                Text(
                  '${r.score!.toStringAsFixed(3)} / 임계값 ${m.threshold.toStringAsFixed(3)}',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: (r.score! / .85).clamp(0.0, 1.0).toDouble(),
              minHeight: 9,
              color: r.novel ? _orange : _teal,
            ),
            const SizedBox(height: 5),
            Text(
              'HR z ${r.features![0].toStringAsFixed(2)} · EDA ×${exp(r.features![1]).toStringAsFixed(2)} · '
              'ACC ${r.accMean!.toStringAsFixed(3)} g · 연속 ${r.streak}/${m.persistWindows}창'
              '${r.active ? ' · 활동 중(알림 보류)' : ''}',
              style: const TextStyle(fontSize: 11, color: _muted),
            ),
          ],
          const SizedBox(height: 6),
          const Text(
            '합성 데이터(가상 아동)로만 학습한 모델입니다. 실제 행동 예측·진단 결과가 아니며, '
            'GSR은 회로 검증 전 HW1 공식을 사용합니다.',
            style: TextStyle(fontSize: 11, color: _muted),
          ),
        ],
      ),
    );
  }

  Widget _signals(CareController c) {
    return _page([
      _section(
        '생체신호',
        subtitle: '측정 변화와 신호 품질을 함께 확인해요.',
      ),
      if (c.mode == InputMode.demo)
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'A/B 개인화 모델 실제 추론',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(
                c.isDemoComparator
                    ? 'C는 비자폐 비교 설정이며 판별 모델을 적용하지 않습니다.'
                    : (c.noveltyDecision == null
                        ? '모델을 불러오는 중 또는 신호 품질 부족'
                        : 'Isolation Forest 이상치 점수 ${c.noveltyDecision!.score.toStringAsFixed(4)} · 임계값 ${c.noveltyDecision!.threshold.toStringAsFixed(4)}'),
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
              if (c.noveltyDecision != null) ...[
                const SizedBox(height: 6),
                Text(
                  '입력 3개: HR ${c.current?.hrBpm?.toStringAsFixed(1)} bpm / '
                  'EDA ${c.current?.edaUs?.toStringAsFixed(3)} µS / '
                  'ACC ${c.current?.movementG?.toStringAsFixed(3)} g',
                  style: const TextStyle(fontSize: 12),
                ),
                Text(
                  '활동 상황: ${_contextKo(c.replayContext)} · ACC Z ${c.noveltyDecision!.accZ.toStringAsFixed(2)}',
                  style: const TextStyle(fontSize: 12, color: _muted),
                ),
              ],
              const SizedBox(height: 5),
              const Text(
                '실제 학습 모델이지만 데이터는 모두 합성입니다. 생체신호 변화 관찰만 가능합니다.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
            ],
          ),
        ),

      // 기존 심박수 차트
      SignalChart(
        title: '심박수',
        unit: 'bpm',
        data: c.history,
        valueOf: (r) => r.hrValid ? r.hrBpm : null,
        color: const Color(0xffCE7069),
      ),

      // BLE 수신 즉시 갱신되는 원시 GSR 진단: 1Hz 집계에 의존하지 않음.
      if (c.mode == InputMode.ble)
        _panel(
          bg: const Color(0xffFFF1E7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('GSR / BLE 수신 진단',
                  style: TextStyle(color: Color(0xff8B4730),
                      fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text('마지막 GSR 원시 ADC: ${c.ble.gsrDebug.latestRaw ?? "--"}  '
                   '(현재 1초 요약: ${c.current?.gsrRaw ?? "--"})'),
              Text('유효 GSR 샘플: ${c.ble.gsrDebug.validRawSamples} / '
                   '${c.ble.gsrDebug.decodedRows}행 · 없음(0xFFFF): '
                   '${c.ble.gsrDebug.missingRawSamples}'),
              Text('GSR 0값: ${c.ble.gsrDebug.zeroRawSamples} · '
                   '최근 유효 샘플: ${c.ble.gsrDebug.lastGsrAt == null ? "없음" : "수신됨"}'),
              Text('BLE notify: ${c.ble.gsrDebug.notificationCount}회 · '
                   '마지막 ${c.ble.gsrDebug.lastNotifySize}B · '
                   '최소/최대 ${c.ble.gsrDebug.minNotifySize}/'
                   '${c.ble.gsrDebug.maxNotifySize}B'),
              Text('해석된 패킷: ${c.ble.receivedPackets} · '
                   '잔여 버퍼: ${c.ble.pendingBytes}B · '
                   '파싱 오류: ${c.ble.invalidPackets} · '
                   '누락: ${c.ble.droppedPackets}'),
              const SizedBox(height: 8),
              Text(c.ble.gsrDebug.diagnosis,
                  style: const TextStyle(fontSize: 12,
                      fontWeight: FontWeight.bold, color: Color(0xff8B4730))),
              const SizedBox(height: 6),
              const Text('시리얼 115200 baud는 BLE 데이터에 영향을 주지 않습니다. '
                  '원시 ADC는 보정 전에도 확인 가능하지만 µS는 보정 후에만 표시됩니다.',
                  style: TextStyle(fontSize: 11, color: Color(0xff765B4E))),
            ],
          ),
        ),

      if (c.mode == InputMode.demo)
        _panel(
          bg: const Color(0xffEAF5F1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '합성 GSR ADC 확인',
                style: TextStyle(fontWeight: FontWeight.w800, color: _teal),
              ),
              const SizedBox(height: 8),
              Text('현재 합성 ADC: ${c.current?.gsrRaw ?? "--"} / 4095'),
              Text('가상 프로필: ${c.selectedDemoProfile} · '
                   '표시 구간: ${c.history.where((r) => r.gsrRaw != null).length}개'),
              const SizedBox(height: 6),
              const Text(
                '시각화·파이프라인 테스트를 위해 임의로 생성한 12비트 ADC 값입니다. '
                '실제 GSR 센서의 보정식이나 32 Hz 원시 샘플을 재현한 값은 아니며, '
                '개인화 AI 모델은 기존 합성 EDA(µS)를 그대로 사용합니다.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
            ],
          ),
        ),

      // In demo mode, the raw ADC is synthetic; BLE values are the actual
      // pre-calibration samples received from firmware.
      SignalChart(
        title: c.mode == InputMode.demo
            ? 'GSR 원시값 · 합성 ADC (실측 아님)'
            : 'GSR 원시 센서값',
        unit: 'ADC',
        data: c.history,
        valueOf: (r) => r.gsrRaw?.toDouble(),
        color: const Color(0xff16A085),
      ),

      // 기존 보정된 EDA 차트
      SignalChart(
        title: '피부전도도',
        unit: 'µS',
        data: c.history,
        valueOf: (r) => r.edaValid ? r.edaUs : null,
        color: _purple,
      ),

      // 기존 움직임 차트
      SignalChart(
        title: '움직임 강도',
        unit: 'g',
        data: c.history,
        valueOf: (r) => r.accValid ? r.movementG : null,
        color: _teal,
      ),

      _panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '개인 기준선 대비 변화',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              '심박수 Z = ${_num(c.assessment?.hrZ, 2)}',
              style: const TextStyle(fontSize: 13),
            ),
            Text(
              '피부전도도 Z = ${_num(c.assessment?.edaZ, 2)}',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 8),
            const Text(
              'Z = 개인 평균에서 얼마나 벗어났는지 나타내는 표준화 점수.\n'
              '임시 Z=1.8 기준은 진단·위험 행동 기준이 아니에요.',
              style: TextStyle(fontSize: 11, color: _muted),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget _events(CareController c) {
    return _page([
      _section(
        '보호자 확인 기록',
        subtitle: '앱 사용 중에만 기록이 유지돼요. 개인 신호 원본은 저장하지 않아요.',
      ),
      if (c.events.isEmpty)
        _panel(
          child: const Column(
            children: [
              SizedBox(height: 18),
              Icon(
                Icons.notifications_off_outlined,
                size: 38,
                color: _muted,
              ),
              SizedBox(height: 8),
              Text(
                '아직 확인 요청 기록이 없어요.',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              SizedBox(height: 18),
            ],
          ),
        ),
      ...c.events.map(
        (event) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _eventTile(c, event),
        ),
      ),
      if (c.events.isNotEmpty)
        TextButton.icon(
          onPressed: () => _confirmDelete(c),
          icon: const Icon(Icons.delete_outline),
          label: const Text('기록 초기화'),
        ),
    ]);
  }

  Widget _eventTile(CareController c, CheckEvent event) {
    final when = event.time;
    final two = (int n) => n.toString().padLeft(2, '0');

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                event.acknowledged
                    ? Icons.check_circle_outline
                    : Icons.notification_important_outlined,
                color: event.acknowledged ? _teal : _orange,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  event.title,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              Text(
                '${two(when.hour)}:${two(when.minute)}:${two(when.second)}',
                style: const TextStyle(color: _muted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            event.reason,
            style: const TextStyle(fontSize: 12, color: _muted),
          ),
          const SizedBox(height: 10),
          if (event.acknowledged)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '보호자 확인 완료',
                  style: TextStyle(
                    color: _teal,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _setObservation(c, event),
                  icon: const Icon(Icons.note_add_outlined, size: 16),
                  label: Text(
                    event.observation == null ? '상황 메모 추가' : '메모 수정',
                  ),
                ),
              ],
            )
          else
            OutlinedButton.icon(
              onPressed: () => c.acknowledge(event),
              icon: const Icon(Icons.done, size: 18),
              label: const Text('확인 완료'),
            ),
        ],
      ),
    );
  }

  Future<void> _setObservation(
    CareController c,
    CheckEvent event,
  ) async {
    final choices = [
      '특별한 변화 없음',
      '활동·운동 중',
      '불편해 보임',
      '도움이 필요했음',
      '신호·착용 문제',
    ];

    final selected = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('확인 당시 관찰 내용'),
        children: [
          ...choices.map(
            (choice) => SimpleDialogOption(
              onPressed: () => Navigator.pop(context, choice),
              child: Text(choice),
            ),
          ),
        ],
      ),
    );

    if (selected != null) {
      c.setObservation(event, selected);
    }
  }

  Future<void> _confirmDelete(CareController c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('기록 초기화'),
        content: const Text('앱에서 생성한 시연 기록을 삭제할까요?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );

    if (ok == true) {
      c.clearEvents();
    }
  }

  Widget _settings(CareController c) {
    return _page([
      _section(
        '센서 연결',
        subtitle: '실제 BLE는 통계적 기준선 분석, 합성 모드는 A/B 학습 모델 직접 추론입니다.',
      ),
      _panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '데이터 입력 방식',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 10),
            SegmentedButton<InputMode>(
              segments: const [
                ButtonSegment(
                  value: InputMode.demo,
                  label: Text('합성 데이터'),
                  icon: Icon(Icons.science_outlined),
                ),
                ButtonSegment(
                  value: InputMode.ble,
                  label: Text('ESP32 BLE'),
                  icon: Icon(Icons.bluetooth),
                ),
              ],
              selected: {c.mode},
              onSelectionChanged: (selected) {
                if (selected.first == InputMode.demo) {
                  c.startDemo();
                } else {
                  c.useBle();
                }
              },
            ),
            const SizedBox(height: 10),
            Text(
              '현재: ${c.mode == InputMode.demo ? '합성 센서 시연' : c.ble.status}',
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
            if (c.mode == InputMode.demo) ...[
              const SizedBox(height: 12),
              const Text(
                '7일간 개별 학습된 모델을 적용할 가상 아동',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('가상 아동 A · ASD'),
                    selected: c.selectedDemoProfile == 'A',
                    onSelected: (_) => c.startDemo(profileId: 'A'),
                  ),
                  ChoiceChip(
                    label: const Text('가상 아동 B · ASD'),
                    selected: c.selectedDemoProfile == 'B',
                    onSelected: (_) => c.startDemo(profileId: 'B'),
                  ),
                  ChoiceChip(
                    label: const Text('비자폐 비교 아동 C'),
                    selected: c.selectedDemoProfile == 'C',
                    onSelected: (_) => c.startDemo(profileId: 'C'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'A·B는 각각 학습한 Isolation Forest 모델로 8일 차를 실시간 판별합니다. C는 비교 화면 전용이며 학습·분류하지 않습니다.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
              const SizedBox(height: 12),
              const Text(
                '7일 학습활동 기준선 비교 (합성 데이터)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 7),
              ...['A', 'B', 'C'].map((id) {
                final ref = SyntheticWeekProfiles.study[id]!;
                final label =
                    id == 'C' ? 'C · 비자폐 비교' : '$id · 자폐 시나리오';

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(
                    '$label  |  HR ${ref['hrMean']!.toStringAsFixed(1)} bpm  |  EDA ${ref['edaMean']!.toStringAsFixed(2)} µS',
                    style: const TextStyle(
                      fontSize: 11,
                      color: _muted,
                    ),
                  ),
                );
              }),
              const SizedBox(height: 9),
              const Text(
                '같은 110 bpm도 개인 기준선에 따라 다르게 해석돼요.',
                style: TextStyle(
                  fontSize: 11,
                  color: _ink,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 7),
              ...['A', 'B', 'C'].map((id) {
                final ref = SyntheticWeekProfiles.study[id]!;
                final z = (110 - ref['hrMean']!) / ref['hrStd']!;

                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '$id · ${id == 'C' ? '비자폐 비교' : '자폐 시나리오'}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: _muted,
                        ),
                      ),
                      Text(
                        'HR Z = ${z.toStringAsFixed(2)} ${id == 'C' ? '· 점수 미사용' : '· 개별 모델 사용'}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                        ),
                      ),
                    ],
                  ),
                );
              }),
              const SizedBox(height: 5),
              const Text(
                '합성 모델은 실제 ESP32 BLE 측정값에 자동으로 적용하지 않습니다. 실측으로 새 7일 데이터를 확보한 뒤 보정·검증해야 합니다.',
                style: TextStyle(fontSize: 11, color: _muted),
              ),
            ],
            if (c.mode == InputMode.ble)
              Text(
                c.lastReceived == null
                    ? '수신된 데이터 없음'
                    : (c.hasRecentData
                        ? '실시간 데이터 수신 중'
                        : '최근 5초 동안 수신 없음 · 재연결/전원 확인'),
                style: TextStyle(
                  fontSize: 12,
                  color: c.hasRecentData
                      ? _teal
                      : const Color(0xffAE6B3C),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      _panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'HW 2 펌웨어 v0.1 UUID',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 7),
            const Text(
              '기기 이름 ASD-Wearable · 158바이트 바이너리 100ms 알림. 이전 NUS/JSON과 호환되지 않습니다.',
              style: TextStyle(fontSize: 12, color: _muted),
            ),
            const SizedBox(height: 12),
            _uuidField(_serviceUuid, 'Service UUID (필수)'),
            _uuidField(_notifyUuid, 'Notify UUID (필수)'),
            _uuidField(_writeUuid, 'Cmd Write UUID (v0.1)'),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: c.mode != InputMode.ble ? null : c.ble.scan,
                icon: const Icon(Icons.bluetooth_searching),
                label: const Text('주변 ESP32 검색'),
              ),
            ),
            const SizedBox(height: 7),
            ...c.ble.devices.map((result) => _deviceTile(c, result)),
            if (c.ble.connected)
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: c.ble.disconnect,
                    icon: const Icon(Icons.link_off),
                    label: const Text('연결 해제'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => _sendFirmwareCommand(c, 'V0.2'),
                    icon: const Icon(Icons.vibration),
                    label: const Text('진동 0.2초'),
                  ),
                ],
              ),
            if (c.ble.connected) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: () => _sendFirmwareCommand(c, 'L1'),
                    child: const Text('LED ON'),
                  ),
                  OutlinedButton(
                    onPressed: () => _sendFirmwareCommand(c, 'L0'),
                    child: const Text('LED OFF'),
                  ),
                  OutlinedButton(
                    onPressed: () => _sendFirmwareCommand(c, 'E2'),
                    child: const Text('이벤트 E2'),
                  ),
                  OutlinedButton(
                    onPressed: () => _sendFirmwareCommand(c, 'S'),
                    child: const Text('상태 S'),
                  ),
                ],
              ),
            ],
            Text(
              kIsWeb
                  ? 'BLE MTU: 웹(Chrome)에서는 확인 불가 · 패킷 오류 수로 판단'
                  : 'BLE MTU: ${c.ble.mtuNow} · 158바이트 패킷에는 MTU 최소 161 (권장 185)',
              style: TextStyle(
                fontSize: 11,
                color: !kIsWeb && c.ble.connected && c.ble.mtuNow < 161
                    ? _orange
                    : _muted,
              ),
            ),
            Text(
              '패킷 수신 ${c.ble.receivedPackets} · 누락 ${c.ble.droppedPackets} · 중복/역순 ${c.ble.duplicatePackets} · 파싱 오류 ${c.ble.invalidPackets}',
              style: const TextStyle(fontSize: 11, color: _muted),
            ),
            Text(
              '마지막 PPG IR ${c.ble.lastPpgIr ?? '--'} · IBI ${c.ble.lastIbiMs ?? '--'} ms · GSR ADC ${c.ble.lastGsrRaw ?? '--'} · 이벤트 ${c.ble.lastEvent}',
              style: const TextStyle(fontSize: 11, color: _muted),
            ),
            const SizedBox(height: 6),
            const Text(
              '심박은 유효 IBI의 중앙값으로 추정합니다. 음수 IBI는 잡음으로 제외합니다. GSR은 보정 전 µS 표시·분석 불가.',
              style: TextStyle(fontSize: 11, color: _muted),
            ),
            const SizedBox(height: 8),
            const Text(
              'GSR 보정 계수 입력 (HW1에서 검증한 경우에만)',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              '현재: ${c.ble.gsrCalibration == null ? '미보정 · EDA는 --' : '${c.ble.gsrCalibration!.label} 적용 · EDA 이용 가능'}',
              style: const TextStyle(fontSize: 11, color: _muted),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _gsrSlope,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '기울기 (µS/ADC)',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _gsrOffset,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: '절편 (µS)',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed: () {
                    c.ble.applyGsrCalibration(const GsrCalibration.hw1Formula());
                    c.resetLiveCalibration();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('HW1 공식 적용 · 새 기준선 측정이 필요합니다'),
                      ),
                    );
                  },
                  child: const Text('HW1 공식 적용'),
                ),
                OutlinedButton(
                  onPressed: () => _applyGsrCalibration(c),
                  child: const Text('검증된 보정식 적용'),
                ),
                TextButton(
                  onPressed: () {
                    c.ble.removeGsrCalibration();
                    c.resetLiveCalibration();
                  },
                  child: const Text('보정 해제'),
                ),
              ],
            ),
            if (c.ble.lastError != null) ...[
              const SizedBox(height: 8),
              Text(
                c.ble.lastError!,
                style: const TextStyle(
                  color: Color(0xffAD554C),
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(height: 12),
      _panel(
        child: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '실제 데이터 연결 시 확인',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            SizedBox(height: 8),
            Text(
              '• 100ms마다 158바이트 바이너리 notify · little-endian\n'
              '• PPG/ACC 100Hz, GSR 원시 ADC 32Hz, IBI 이벤트성\n'
              '• 0xFFFF GSR 없음 · IBI 0 없음 · 음수 잡음\n'
              '• HR은 유효 IBI 축적 후 계산 · EDA 보정 전 미표시\n'
              '• 원본 CSV 115200 baud, # 로그는 파싱 제외\n'
              '• 합성 A/B 모델은 실측에 적용하지 않음\n'
              '• 실측은 5분 기준선 후 공용 실측 AI 모델(v0.7) 적용',
              style: TextStyle(
                fontSize: 12,
                color: _muted,
                height: 1.6,
              ),
            ),
          ],
        ),
      ),
    ]);
  }

  Future<void> _sendFirmwareCommand(
    CareController c,
    String command,
  ) async {
    final sent = await c.ble.sendCommand(command);

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent
              ? '명령 $command 전송됨 · 실제 실행은 펌웨어에서 확인'
              : '전송 실패: ${c.ble.lastError ?? '원인 미상'}',
        ),
      ),
    );
  }

  void _applyGsrCalibration(CareController c) {
    final slope = double.tryParse(_gsrSlope.text.trim());
    final offset = double.tryParse(_gsrOffset.text.trim());

    if (slope == null ||
        offset == null ||
        !slope.isFinite ||
        !offset.isFinite ||
        slope == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('HW1의 검증된 기울기와 절편을 입력해 주세요'),
        ),
      );
      return;
    }

    c.ble.applyGsrCalibration(
      GsrCalibration(
        slopeUsPerAdc: slope,
        offsetUs: offset,
      ),
    );

    c.resetLiveCalibration();

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('보정식 반영 · 새 기준선 측정이 필요합니다'),
      ),
    );
  }

  Widget _uuidField(
    TextEditingController control,
    String label,
  ) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TextField(
          controller: control,
          style: const TextStyle(fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            labelText: label,
            border: const OutlineInputBorder(),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 13,
            ),
          ),
        ),
      );

  Widget _deviceTile(
    CareController c,
    ScanResult result,
  ) {
    final display = result.advertisementData.advName.isNotEmpty
        ? result.advertisementData.advName
        : result.device.remoteId.toString();

    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.bluetooth, color: _teal),
      title: Text(
        display,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13),
      ),
      subtitle: Text(
        result.device.remoteId.toString(),
        style: const TextStyle(fontSize: 10),
      ),
      trailing: OutlinedButton(
        onPressed: () async {
          c.useBle();
          await c.ble.connect(
            result,
            serviceUuid: _serviceUuid.text,
            notifyUuid: _notifyUuid.text,
            writeUuid: _writeUuid.text,
          );
        },
        child: const Text('연결'),
      ),
    );
  }
}
