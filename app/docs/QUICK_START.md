# CARE:SENSE v0.6 · HW2 BLE binary v0.1 통합

## Mac에서 실행

1. `CARE_SENSE_HW2_PROTOCOL_V01_v06.zip`을 **Downloads**에 저장한다.
2. 아래 한 줄을 그대로 실행한다. 앞 명령이 실패하면 `&&`로 다음 명령이 실행되지 않는다.

```bash
cd ~/Downloads && mkdir -p CARE_SENSE_V06 && unzip -oq CARE_SENSE_HW2_PROTOCOL_V01_v06.zip -d CARE_SENSE_V06 && cd CARE_SENSE_V06/care_sense_v2 && bash scripts/setup.sh && flutter test && flutter run -d macos
```

3. macOS 창이 안 뜨면 같은 터미널의 다른 창에서 `open -n "$PWD/build/macos/Build/Products/Debug/care_sense.app"` 실행.
4. `연결 → ESP32 BLE → 주변 ESP32 검색 → ASD-Wearable → 연결`.

## 데모와 실측 구분

- `연결 → 합성 데이터` : A/B 각각 7일 학습된 합성 Isolation Forest 모델과 8일 차 재생, C는 비교 전용.
- `연결 → ESP32 BLE` : 바이너리 v0.1 원시 데이터 수신, 1Hz 생체신호 요약. A/B 합성 모델 자동 적용 없음.
- `GSR 보정 계수`는 HW1에서 검증한 실측 기울기/절편만 입력할 것. 미보정 시 EDA는 `--`, 탐색적 복합 변화 알림은 동작하지 않음.
- `BLE MTU`가 161 미만인 상태로 머물면 HW2에게 MTU 및 전송 구조 조정 요청.
- `연결` 화면의 수신/누락/파싱 오류 숫자와 IBI·ADC 정보로 HW 통신 디버깅.

## 별도 시리얼 원시자료 기록

```bash
python3 -m pip install pyserial
python3 tools/serial_capture_v01.py /dev/cu.usbserial-XXXX --seconds 60
```

## 테스트

```bash
flutter test
python3 tools/test_protocol_v01.py
```

`flutter test`는 Dart 파서·합성 모델 관련 자동 테스트, Python 테스트는 순수 바이너리 레퍼런스를 검증한다. 실제 ESP32 연결은 별도 검증 필요.

### 주의

- `firmware/ESP32_BLE_LINK_TEST` 및 `firmware/ESP32_REAL_SENSOR_STARTER`는 과거 NUS/JSON 통신용 예제이며 **새 v0.1 기기와 호환되지 않음.** HW2 실제 펌웨어가 기준이다. 혼동 방지를 위해 이번 ZIP에서는 예제를 `firmware/legacy_nus_json_examples`로 이동했다.
- 이전 v0.5에서 새 펌웨어로 연결하면 JSON 파싱이 실패한다. 반드시 v0.6 앱으로 실행할 것.
- 본 앱은 의료기기·응급 감시·실사용 행동 예측기로 검증되지 않았다.
