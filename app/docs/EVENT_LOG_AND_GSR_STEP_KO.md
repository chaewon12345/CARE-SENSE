# v0.8.1 — 이벤트 기록 + GSR 급등(땀/전극) 처리

## 1. 무엇이 문제였나 (device-monitor-261129-173149.log)

| 시각 | 원시값 | 의미 |
|---|---|---|
| 17:43:30 | — | 5분 AI 기준선 **성공** (EDA 21.2 µS) |
| 17:44:42 | gsr_raw 896 → 0 (약 5초, 손 움직임 0.003 g) | 손을 가만히 둔 상태에서 GSR이 ADC 바닥(0)까지 내려감 = **포화** |
| 17:44:45~ | raw 0~375 (≈ 37~50 µS) 유지 | 4분 넘게 안 내려옴 |
| 17:47 | — | v0.8.0: 20초 거부 뒤 "새 수준"으로 받아들여 **실측 AI 오경보**(EDA 비율 ×1.9), 이어서 예측 데모도 오경보 |

반대로 BOOT 마커(event=1)를 찍은 깊은 숨 3회는 +28 %, +34 %, +69 %로 올랐다가 35~47초 안에 절반 넘게 회복했다.
→ **진짜 반응은 올랐다가 내려오고, 땀/전극 급등은 안 내려온다.**

## 2. 바뀐 규칙 (`live_features.py` = `live_novelty_pipeline.dart`)

1. 최근 10초 기준값보다 **50 % 넘게** 바뀌거나 **49 µS 이상(ADC 바닥)** 이면 그 GSR 값은 바로 쓰지 않고 **보류**한다.
2. 보류 중 원래 수준(±50 %)으로 **돌아오면** `EDA_RECOVERED`로 기록하고 데이터를 다시 쓴다 (실제 반응/손가락 움직임).
3. **60초(`step_confirm_s`)가 지나도 안 돌아오면** `EDA_STEP_CONFIRMED`로 기록하고, 기준선 EDA를 새 수준에 맞춰 다시 정한다(`EDA_REANCHOR`). **알림은 나가지 않는다.**
4. 49 µS 이상(포화) 값은 절대 받아들이지 않는다. 포화가 계속되면 판정은 계속 보류된다.
5. 보류가 20초를 넘은 창은 `eda_step_hold`("GSR 급등 · 확인 중")로 표시된다.
6. 10초 넘게 접촉이 없으면(센서 뺌) 기준값을 지우고 새로 시작한다.

**기준선 측정 중**에는:
- 300초가 다 찼는데 급등을 보류하는 중이면 최대 60초 더 기다린다.
- 기준선 중 급등이 확정되면 → 기준선 **실패 `eda_step`**
- 300초 중 30초 넘게 GSR이 거부되면 → 기준선 **실패 `eda_artifact`**
- AI 기준선이 실패하면 규칙 기준선도 같이 지운다. 화면에는 **"실패 · 다시 측정"**(빨강)으로 표시한다. 이전에는 같은 5분 데이터로 만든 규칙 기준선 때문에 "완료"로 보였다.

> 한계: 실제로 60초 넘게 EDA가 50 % 넘게 오른 상태가 유지되는 반응도 이 규칙에서는 "땀 급등"으로 처리된다. 심박 변화는 그대로 판정에 쓰인다. 아동 실측 데이터로 다시 확인해야 한다.

## 3. 이벤트 기록

홈 → **이벤트 기록** 패널. 최근 8개를 보여 주고, **CSV 복사** 버튼을 누르면 전체 기록을 클립보드에 복사한다(크롬에서도 동작). `flutter run`이나 크롬 개발자도구 콘솔에도 `#EVT,...` 줄로 찍힌다.

CSV: `phone_time,device_t_ms,kind,detail`
`device_t_ms`는 그 1초 데이터의 ESP32 `t_ms`라서 `device-monitor-*.log`의 첫 열과 그대로 맞춰 볼 수 있다.

| kind | 언제 | ESP32 E코드 |
|---|---|---|
| BASELINE_START | 기준선 버튼 | E3 |
| STABILIZED | 착용 안정화 끝, 5분 측정 시작 | — |
| BASELINE_OK / BASELINE_FAIL | 기준선 결과(실패 이유 포함) | E4 / E5 |
| BASELINE_RESET | 기준선 초기화 | — |
| ALERT_LIVE / ALERT_PREDICT / ALERT_RULE | 알림 | E6 / E7 / — |
| EDA_JUMP | 50 % 넘는 GSR 상승 보류 시작 | E8 |
| EDA_SATURATED | ADC 바닥(≥ 49 µS) | E11 |
| EDA_STEP_CONFIRMED / EDA_REANCHOR | 60초 동안 안 내려옴 → 기준 재설정 | E9 / — |
| EDA_RECOVERED | 보류 중 원래대로 내려옴 | E10 |
| DEVICE_MARKER | 펌웨어 event=1(BOOT) / 2(E2) | — |
| STREAM_GAP | 10초 넘게 데이터 없음 | — |

### ESP32 시리얼 로그에도 남기기 (HW2 펌웨어)

스위치 **"ESP32 시리얼 로그에도 E코드 남기기"**가 켜져 있으면 앱이 `E3`~`E11`을 Write Cmd로 보낸다. 펌웨어가 지금 `E2`만 처리한다면 아래처럼 숫자를 그대로 다음 행 `event`에 넣도록 바꾼다.

```cpp
// onWrite(cmd) 안에서
if (cmd.length() >= 2 && cmd[0] == 'E') {
  int code = cmd.substring(1).toInt();       // "E9" -> 9
  if (code >= 1 && code <= 255) pendingEvent = (uint8_t)code;  // 다음 CSV/BLE 행의 event 열
}
```

그러면 PlatformIO `device-monitor-*.log`의 마지막 열에 `3`(기준선 시작), `9`(급등 확정) 같은 코드가 찍힌다.

## 4. 로그로 바로 재현하기

```bash
python3 tools/live_model/replay_device_log.py data/hw3_real/device-monitor-261129-173149.log
python3 tools/live_model/replay_device_log.py LOG --start 282 1097    # 기준선 버튼 누른 시각(초)
```

이 스크립트는 기준선 결과, 알림, GSR 보류/확정/회복, BOOT 마커와 마커 뒤 EDA 변화(%)·반 회복 시간을 시각과 함께 출력한다.

테스트: `tools/live_model/test_step_filter.py` (Python), `flutter test`.
실측 로그 1번 세션을 `live_parity_probe_cases.json`에 parity probe로 추가했다(`make_real_step_probe.py`). 그래서 Dart가 같은 로그에서 Python과 똑같이 보류→확정→재설정하고, 알림을 내지 않는지 확인한다. `train_live_model.py`를 다시 돌리면 probe 파일이 새로 써지므로 그다음에 `make_real_step_probe.py`도 다시 실행할 것.
