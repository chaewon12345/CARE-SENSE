# CARE:SENSE v0.8.1 – 실측 변화 감지 + 5분 전 예측 데모

## v0.8.1 (2026-11-29, device-monitor-261129 실측 반영)
- **GSR 급등(땀/전극) 처리:** 50 % 넘는 급등이나 ADC 포화는 보류합니다. 60초 안에 내려오면 실제 반응으로 보고, 안 내려오면 기준 EDA를 다시 맞춥니다(알림 없음). 실측 로그 오경보 2건 재현 → 0건
- **기준선 실패를 "완료"로 표시하던 문제 수정:** 기준선 끝 무렵 급등은 `eda_step` 실패로 처리하고, 화면에 "실패 · 다시 측정"을 띄웁니다
- **이벤트 기록:** 기준선/알림/GSR 판단 + ESP32 `t_ms` 기록, CSV 복사, ESP32 시리얼 로그용 `E3~E11` 마커 → [docs/EVENT_LOG_AND_GSR_STEP_KO.md](docs/EVENT_LOG_AND_GSR_STEP_KO.md)
- 로그 재현 도구 `tools/live_model/replay_device_log.py`. 수정 전 파일: `_backup_20261129_before_v081/`

---
## (이전) v0.8.0 – 실측 변화 감지 + 5분 전 예측 데모

## v0.8.0 (2026-11-28)
- **5분 내 이상행동 예측 데모** 추가 (가상 라벨 학습, Gradient Boosting). 홈 화면 실측 AI 패널 아래 표시. 가상 평가에서 전조가 있는 경우의 31%를 평균 약 1분 44초 전에 알림, 오경보 0.06회/시간. **실제 예측 성능 아님** → [docs/PREDICTION_DEMO_KO.md](docs/PREDICTION_DEMO_KO.md)
- 기존 변화 감지(Isolation Forest)는 그대로

---
## (이전) v0.7.1 – 실측 BLE AI 모델 + HW1 GSR 공식

## v0.7.1 변경 (2026-11-28, HW3 실측 테스트 반영)
- 기준선 전 **착용 안정화 자동 대기**, 기준선 GSR 드리프트 검사
- **GSR 손가락 움직임 튐 제거**, **움직임 중 HR 보류(> 0.25 g)**
- 크롬(웹) 실행 지원: `webOptionalServices`, `setup.sh`에 web 추가, 웹 MTU 경고 숨김
- 합성 데이터 재생성·재학습 → [docs/LIVE_MODEL_KO.md](docs/LIVE_MODEL_KO.md) 맨 위 표
- zip에는 `pubspec.lock`을 넣지 않음 (Flutter 버전마다 새로 생성되도록). 수정 전 파일: `_backup_20261128_before_v071/`


## v0.7.0 변경 (2026-11-27)
- **실측(ESP32 BLE) 모드에도 Isolation Forest 적용**: 착용자 5분 기준선 대비 30초 창(15초 간격) 이상치 점수 → 45초 지속 시 보호자 확인. 합성 가상 아동 128명으로 학습한 공용 모델이라 새 아이도 재학습 없이 기준선만 측정. 자세한 내용·한계: [docs/LIVE_MODEL_KO.md](docs/LIVE_MODEL_KO.md)
- **GSR HW1 공식(펌웨어 v0.3) 기본 적용**: raw→kΩ→µS. 손가락 착용 47~51 kΩ ≈ 20 µS, 미착용 invalid.
- 홈 화면: `5분 AI 기준선 측정` 버튼, `실측 AI 모델` 패널(점수/임계값/연속 창/보류 사유).
- 시리얼 속도 문서·도구를 펌웨어 v0.3과 같은 **115200**으로 통일.
- 기존 A/B 합성 모델은 그대로이며 여전히 실측에는 쓰지 않음. 수정 전 파일: `_backup_20261127_before_live_model/`
- Flutter SDK가 없는 환경에서 작성 → Mac에서 `flutter test` 필요.

---
## (이전) v0.6.2 – 가상 GSR ADC + HW2 바이너리 v0.1 통합

아동 생체신호 변화 관찰용 시제품. **실제 자폐 아동의 이상행동을 판별하거나 예방한다는 임상적 검증은 없다.**

- **합성 비교 모드:** A/B 가상 프로필 각각 7일 학습 Isolation Forest, C는 비교군 (v0.5 유지)
- **실제 ESP32 BLE 모드:** HW2 `ASD-Wearable`/158바이트 Little Endian/100ms/10개 원시샘플
- **앱 화면:** 1초 집계의 HR(유효 IBI 기반), 동적 ACC RMS, HW1 보정 후 EDA, 패킷 통계/이벤트 마커, 수동 모터/LED 테스트
- **시리얼 로거:** 115200 baud CSV, 주석·헤더 제외 및 원시 이벤트 유지

시작: [docs/QUICK_START.md](docs/QUICK_START.md)

공식 HW 계약: [docs/HW_BLE_PROTOCOL.md](docs/HW_BLE_PROTOCOL.md)

## SW 담당과 HW 담당이 확인할 것

- HW2: BLE 이름과 UUID, 158바이트 길이, MTU, `seq` 연속성, PPG/ACC 100Hz, GSR 32Hz, IBI 음수 규칙
- HW1: `gsr_raw` 12bit ADC→ µS **검증된 보정식** 제공
- HW3: 손가락·손목·전극 상태에 따른 IBI/EDA 측정 신뢰도 검증
- SW: Flutter 파싱/1Hz 집계 및 원본 저장, 이벤트 기록, 이후 장기간 HRV/EDA 특징 모델 확장

## 검증 한계

현재 바이너리 파서의 필드 위치·부호·결측값·헤더·순서 처리 코드는 제공된 명세로 작성되었다. Python reference 테스트는 실행하였지만, 이 작업 환경에는 Flutter SDK 및 ESP32 보드가 없어 실제 Mac 빌드와 무선 실측 테스트는 미수행이다. HW2 팀원과 함께 60초 패킷 누락/MTU 검증이 필요하다.

## v0.6.1 GSR 수신 디버깅 패치

- BLE Notify / 158B 패킷 / 실제 `gsr_raw` 샘플을 **독립적으로** 집계해 `신호 → GSR / BLE 수신 진단`에 표시합니다.
- 기존 `c.current`의 1Hz 요약 업데이트를 기다리지 않고, 수신 즉시 GSR ADC값을 확인합니다.
- 하드웨어 팀에서 정상 GSR 센서값이 시리얼에 출력되는데 앱 값이 없을 때, [GSR_BLE_DEBUG_KO.md](docs/GSR_BLE_DEBUG_KO.md)를 확인하세요.
- 원시 ADC와 보정된 EDA(µS)는 다른 값입니다. 보정 없이 µS를 만들어 표시하지 않습니다.


## v0.6.2 추가: 가상 GSR ADC 값/차트

- 이전 버전의 A·B·C 8일 리플레이는 `eda_tonic_us`만 있고 원시 `gsr_raw`가 없었어요. 이제 12비트 `gsr_adc_synthetic` 필드를 추가했습니다.
- **연결 → 합성 데이터 → A/B/C 선택 → 신호** 화면에서 `합성 GSR ADC 확인`과 `GSR 원시값 · 합성 ADC (실측 아님)` 그래프를 확인할 수 있습니다.
- 단지 그래프가 동작하도록 `800 + EDA(µS) × 500 + 작은 결정적 변동`이라는 **임의 시각화 식**을 사용합니다. 이 값은 **GSR 센서의 실제 ADC/µS 보정식이 아니며** 실제 32 Hz 원시 GSR 데이터를 재현하지도 않습니다.
- 입력 `eda_tonic_us`와 기존 A/B Isolation Forest **모델 특징, 임계값, BLE 데이터 파서, GSR 보정 처리**는 그대로 유지됩니다. 추가된 합성 ADC는 **판별 모델에 사용하지 않습니다.**
- CSV `data/three_person_8days_15s_features_SYNTHETIC.csv`와 `data/day8_replay_with_demo_alerts_SYNTHETIC.csv`에는 `gsr_adc_synthetic` 열이 추가되어 있습니다. 신호 유효성이 없는 일부 구간의 ADC는 빈 값입니다.
- 실제 센서 확인은 기존 **연결 → ESP32 BLE → 신호 → GSR/BLE 수신 진단**을 이용하세요. 합성 GSR이 나온다는 것이 BLE 수신 성공을 뜻하지 않습니다.

실행 (Mac, Flutter 설치 필요):

```bash
cd ~/Downloads && mkdir -p CARE_SENSE_V062 && unzip -oq CARE_SENSE_GSR_SYNTHETIC_ADC_v062.zip -d CARE_SENSE_V062 && cd CARE_SENSE_V062/care_sense_v2 && bash scripts/setup.sh && flutter test && flutter run -d macos
```

주의: 이 생성 환경에 Flutter SDK가 없어 실제 `flutter test`/macOS 빌드를 재현하지 못했습니다. Dart 테스트 코드를 추가했고, 합성 JSON·CSV가 서로 동일한 ADC 값을 포함하는지 Python으로 검증했습니다.
