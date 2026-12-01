# CARE:SENSE 합성 GSR ADC (v0.6.2)

## 왜 추가했나요?

기존 A/B/C 합성 데이터에는 `eda_tonic_us`(보정된 것처럼 표현한 가상의 피부전도도)만 있었고, `gsr_raw`에 대응하는 값이 없어 `신호 → GSR 원시 센서값` 그래프가 항상 비어 있었어요.

## 입력과 변환

- 앱 가상 모드: `assets/replay/day8_three_profiles.json` 각 프레임 배열 마지막 필드 `gsr_adc_synthetic`
- 보존값: `eda_tonic_us`와 기존 A/B 모델 결과
- 임의 식: `clip(round(800 + 500 * eda_tonic_us + ((15초 tick * 17) % 31 - 15)), 0, 4095)`
- '15초 tick'은 리플레이 시각을 자정 이후 15초 구간으로 바꾼 정수
- 유효하지 않은 신호는 `null`(CSV에서는 빈 값)
- 사용 위치: `lib/services/day8_replay.dart`가 `SensorReading.gsrRaw`로 전달; `lib/ui/app_shell.dart`가 화면에 합성임을 표시
- 구버전 리플레이를 열어도 동일한 합성 식으로 가상 ADC를 생성하는 대체 경로가 있음

**이 식의 800과 500은 하드웨어 보정식이 아닙니다. 실제 회로의 GSR ADC가 EDA µS와 어떤 관계인지 알려주지 않아요.** 센서 아날로그 프런트엔드와 회로 구성에 따라 실제 측정값은 달라져요. 실제 BLE에서 수신한 `gsr_raw`에는 이 합성 변환을 적용하지 않습니다.

## 테스트 체크리스트

1. `연결 → 합성 데이터 → A` 선택 후 `신호` 화면으로 이동
2. 2초 이상 지나면 '합성 GSR ADC 확인'의 마지막 ADC와 GSR 그래프에 데이터가 나타나야 함
3. B, C도 각각 고유한 패턴이 나타나야 함. 단, C는 모델 판별/알림 대상이 아님
4. 데모의 EDA(µS) 차트와 A/B 이상치 점수가 기존과 같은지 확인
5. BLE로 전환하면 합성 ADC가 지워지고, 센서에서 받은 실제 패킷만 표시되는지 확인
6. 실측 ADC가 안 보이면 `GSR / BLE 수신 진단`의 Notify/Packet/Valid GSR 수를 확인

관련 단위: `gsr_adc_synthetic` = 시뮬레이션용 12bit 카운트; `eda_tonic_us` = 합성 전도도 µS; 실기기의 `gsr_raw` = 보정 전 ADC.
