# CARE:SENSE ↔ HW2 공식 통신 규격 v0.1 (2026-11-25 통합)

**출처: 채원(HW2)이 제공한 펌웨어 출력 형식 v0.1.** 이전 CARE-SENSE-01/Nordic UART/JSON 규격은 사용하지 않는다.

## 1. BLE 접속

| 항목 | 값 |
|---|---|
| Device advertising | `ASD-Wearable` |
| Service | `7a1e0001-5a1d-4c3b-9e2f-1b2c3d4e5f60` |
| Notify Data | `7a1e0002-5a1d-4c3b-9e2f-1b2c3d4e5f60` |
| Write Cmd | `7a1e0003-5a1d-4c3b-9e2f-1b2c3d4e5f60` |
| Packet interval | 100ms |
| Packet size | 158 bytes, **little endian** |
| ATT MTU | 161 이상 필요 (HW2 목표 185) |

표준 BLE 알림은 ATT MTU에서 3바이트를 제외한 크기를 보낼 수 있다. 158바이트가 한 번에 전달되려면 실제 MTU가 161 이상이어야 한다. macOS/iOS의 MTU는 자동 협상되며 앱에서 강제로 185로 고정할 수 없다. 161 미만이면 HW2가 패킷 분할/재구성 규격을 추가하거나 개당 행 수를 줄여야 한다. **기존 장치의 158바이트 프레임이 BLE로 분할되면 순차 전송·바이트 유지가 전제되어야 한다.**

## 2. 헤더 (8 bytes)

| Offset | type | 내용 |
|---:|---|---|
| 0 | u8 | version=1 |
| 1 | u8 | row_count=10 |
| 2 | u16 | packet `seq`, wrap 65535→0 |
| 4 | u32 | 첫 샘플 `t_ms` |

## 3. 본문 (10 × 15 bytes)

`row i`의 offset=`8+15*i`; `t_ms=(t0+10*i) mod 2^32`.

| offset | type | 내용 |
|---:|---|---|
| +0 | u32 | MAX30102 `ppg_ir` raw |
| +4 | i16 | ax, mg (g × 1000) |
| +6 | i16 | ay, mg |
| +8 | i16 | az, mg |
| +10 | u16 | gsr_raw ADC, 0xFFFF = 없음 |
| +12 | i16 | ibi_ms, 0 = 없음, 음수 = 잡음 의심 |
| +14 | u8 | event, 0 = 없음 |

**원본 실측값 그대로 저장해야 하는 정보:** PPG raw, IBI 이벤트 (음수도 버리지 않고 잡음으로 기록), GSR 원시 ADC, 3축 가속도, event, seq, ESP32 uptime.

### 현재 Flutter 처리

- `FirmwarePacketDecoder`는 158바이트 패킷 헤더/필드를 파싱한다. 분할/연속 notify도 순서가 유지되면 버퍼로 재조립한다. seq 누락·중복 추정치를 보여준다. CRC가 없으므로 유효 헤더라도 본문 비트 오류까지 검증할 수는 없다.
- `FirmwareAggregator`는 100Hz 데이터를 1초씩 묶어 화면에 요약한다. 유효 양수 IBI 최근 값의 중앙값으로 bpm **추정치**를 생성하고, 동적 가속도 RMS를 근사한다. **HRV(RMSSD, LF/HF)는 아직 구현하지 않았다.** 이 계산에는 장시간의 유효 IBI와 별도 신호품질 검증이 필요하다.
- GSR은 `gsr_raw`를 그대로 µS로 사용하지 않는다. HW1의 검증된 `EDA_µS = slope × gsr_raw + offset` 보정식을 앱에 입력하기 전에는 EDA 표시/분석을 하지 않는다. 이 식이 선형으로 충분한지는 HW1이 센서와 알려진 저항으로 반드시 검증한다.
- `lux`는 BLE v0.1에 포함되지 않으므로 비어 있는 것으로 유지한다.
- 앱의 A/B 모델은 **합성 7일 데이터** 전용. 실측 BLE 데이터로 추론하지 않는다. 현 센서 요약값은 사용자 상태 변화를 살펴보는 데모 목적일 뿐 이상행동 판별 근거가 아니다.

## 4. HW2 명령

`Write Cmd`에 ASCII 단문을 보낸다 (`\n` 없이). 앱 연결 탭에는 아래 테스트 버튼이 있다.

| 앱 버튼 | payload | 의미 |
|---|---|---|
| 진동 0.2초 | `V0.2` | 착용 전 안전한 모형 테스트 전용 |
| LED ON/OFF | `L1` / `L0` | LED 상태 변경 |
| 이벤트 마커 | `E2` | 다음 행 event=2 |
| 통계 | `S` | 펌웨어 통계 요청 |

`V3`, `V0`, `P0x3F`, `C0`, `C1` 명령도 `sendCommand()`에서 지원한다. 실제 사용 전 HW팀이 진동 세기와 착용 안전성을 검증할 것. 앱은 아동이 착용한 진동 장치를 자동으로 울리지 않는다.

## 5. 시리얼 CSV 별도 수집

115200 baud, `t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event`.

상태 줄 `#...`은 건너뛰고 헤더는 한 번만 저장한다. `tools/serial_capture_v01.py`가 CSV를 저장한다 (앱은 BLE 직접 수신; PC USB 시리얼 수집은 별도 툴).

```bash
python3 -m pip install pyserial
ls /dev/cu.*
python3 tools/serial_capture_v01.py /dev/cu.usbserial-XXXX --seconds 60
```

60초 목표 샘플수 PPG≈6000, GSR≈1920. 샘플 수가 맞더라도 센서 신호 품질과 정확도가 검증되었다는 뜻은 아니다.

## 6. HW 통합 점검표

1. ESP32 `ASD-Wearable` 검색, UUID 3종 일치 확인.
2. 앱에서 BLE MTU ≥161 확인; 수신된 알림 실제 바이트 길이 158 검증.
3. 60초간 600개 패킷, PPG/ACC 6000행, GSR 약 1920 유효행이 나오는지 확인.
4. 패킷 누락/중복(순환 포함), 음수 IBI 표시, ADC 결측 표시 확인.
5. HW1 제공 보정식 적용 후에만 EDA µS 유효값 표시.
6. LED/이벤트/진동 테스트는 착용 전 모형에서 실시.
7. 합성 A/B/C 모델과 실측 센서 분석을 분리하여 안내.
