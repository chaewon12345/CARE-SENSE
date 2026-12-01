# CARE:SENSE GSR/BLE 수신 점검 (HW2 v0.1 / 앱 디버깅 패치)

## 발견한 사실

- ESP32의 **Serial CSV 115200 baud**와 Flutter의 **BLE Notify**는 다른 경로입니다. 시리얼 속도 조정만으로 앱 BLE에 GSR이 전달되지는 않습니다.
- 158바이트 패킷은 `8B 헤더 + 10행 × 15B`이며 각 행의 `+10` 오프셋 `u16 little-endian`이 `gsr_raw`입니다.
- `0xFFFF`는 **측정 없음**입니다. GSR 32Hz, PPG 100Hz이므로 대략 3행 중 1행에만 값이 있는 것이 정상입니다.
- `lib/services/firmware_v01_aggregator.dart`는 100행(약 1초) 후에만 화면 값을 보내므로, 기존 `c.current?.gsrRaw` 디버그는 BLE 수신 직후 값이 아닙니다.
- 메인 `EDA(µS)`는 검증된 `ADC→µS` 보정식을 입력하기 전까지 `--`가 맞습니다. 이를 센서 미수신으로 오해하면 안 됩니다.
- 파일의 배선/펌웨어 변경 사항은 **업로드에 없으므로**, 시리얼값과 BLE 패킷의 실제 일치 여부까지 확정할 수 없습니다.

## 이번 패치

1. 실시간 Notify 횟수/바이트 수, 158바이트 프레임 파싱 수, 잔여 바이트, 오류/누락을 표시합니다.
2. 1초 집계와 독립적으로 `gsr_raw` 유효값 수, `0xFFFF` 수, 마지막 원시 ADC값을 표시합니다.
3. 홈의 피부전도도 카드에서도 **보정 전 원시 ADC** 수신 여부를 볼 수 있습니다. 아직 µS로 표시하지는 않습니다.
4. `flutter test`에 10행 바이너리 패킷의 GSR 수신과 결측 분리 테스트를 추가했습니다.

## 시연 시 체크 순서

앱 실행 → 하단 **연결** → `ASD-Wearable` 검색/연결 → **신호** 탭에서 **GSR / BLE 수신 진단** 확인.

- `BLE notify = 0`: UUID/Notify 설정, 보드 펌웨어/전원, 실제 MTU 검사. MTU는 최소 161, 목표 185.
- `notify > 0`이고 `해석된 패킷 = 0`: 158바이트 프레임 수신/분할 순서/버전/패킷 크기 조사. 알림 `마지막 N B`와 잔여 버퍼 확인.
- `해석된 패킷 > 0`, `GSR 유효값 = 0`, `0xFFFF = 행 수`: ESP32 시리얼과 별개로 BLE 패킹 버퍼의 `gsr_raw`가 채워지지 않는 상황. HW2 담당자에게 확인 요청.
- `GSR 유효값 > 0`, `EDA = --`: GSR 원시 데이터 수신 성공. HW1 보정식 미입력 상태에서는 정상적인 UI임.
- `유효값 > 0`인데 1Hz GSR 그래프가 비어 있음: 원시 데이터 카운터와 1초 프레임 누락 수를 비교. BLE 누락이 심하면 100행 집계가 지속적으로 리셋될 수 있음.

## HW2 펌웨어에서 확인할 구조 (예시, 그대로 복붙하는 완성 코드 아님)

1. GSR 32Hz 측정 시 원시 ADC 값을 확인하고, 해당 100Hz 행의 `gsr_raw` 필드에 넣습니다.
2. GSR을 측정하지 않은 행에만 `0xFFFF`를 넣습니다.
3. **시리얼 출력에 사용한 GSR 변수와 BLE 패킷에 기록하는 값이 같은지** 확인합니다.
4. `memcpy`, `write16` 등에서 `gsr_raw`를 반드시 `row_offset + 10`에 **little-endian uint16**으로 써야 합니다.
5. 보드의 GSR 샘플 개수와 Flutter의 유효 GSR 샘플 개수를 60초 동안 비교합니다. 목표는 약 1,920개이나 실제 구현·누락에 따라 달라질 수 있습니다.

### 검증해야 하는 펌웨어 의사 코드

```cpp
uint16_t rowGsr = 0xFFFF;
if (isNewGsrSample) {
    rowGsr = gsrRawAdc;  // 시리얼에 출력한 바로 그 측정값
}
// BLE row의 +10 위치, little endian uint16
packet[rowOffset + 10] = uint8_t(rowGsr & 0xFF);
packet[rowOffset + 11] = uint8_t((rowGsr >> 8) & 0xFF);
```

보드 코드에서 32Hz 값을 새로 읽는 **일정 관리 방식**에 따라 `isNewGsrSample`을 처리해야 합니다. 위 코드는 설명용이며 센서 보정·타이밍을 대신하지 않습니다.

## 실행

```bash
cd ~/Downloads/care_sense_v2
flutter pub get
flutter test
flutter run -d macos
```

프로젝트 폴더는 ZIP을 풀어서 실제 `pubspec.yaml`이 있는 위치를 사용하세요. 앱이 자동으로 전면 표시되지 않을 경우 `open -n build/macos/Build/Products/Debug/care_sense.app`.

**주의:** 이 수정은 수신 오류의 위치를 알려주는 진단 기능이며, 실물 펌웨어가 잘못 송신하는 경우 Flutter만으로 그 데이터를 복구할 수는 없습니다.
