# 펌웨어 출력 형식 v0.1 (채원 → 연우)

## 1. 시리얼 CSV (921600 baud)

`#`으로 시작하는 줄은 상태/로그이므로 파싱할 때 건너뛴다.

```
t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event
```

| 필드 | 내용 |
|---|---|
| t_ms | ESP32 부팅 후 ms (`millis()`). 행 = PPG 샘플 1개 = 100 Hz |
| ppg_ir | MAX30102 IR raw |
| ibi_ms | 봉우리를 확정한 행에만 값이 있다. **양수 = 정상, 음수 = 잡음 의심** (300~1500 ms 범위 밖이거나 최근 5개 중앙값보다 20% 넘게 튐). 비어 있으면 없음 |
| gsr_raw | ADC 12bit, 16회 평균. 32 Hz라 약 3행에 1번만 값이 있다 |
| ax, ay, az | g 단위, 측정 범위 ±8g |
| lux | 비어 있음 (BH1750 미연결) |
| event | 1 = BOOT 버튼, 앱에서 보낸 `E<n>`이면 n |

- IBI 값은 봉우리 확정 때문에 실제 봉우리보다 약 0.3초 늦게 찍힌다. 간격 값 자체는 샘플 번호로 계산하므로 지연의 영향을 받지 않는다.
- 60초마다 `# 60.0s: rows(ppg)=… gsr=…` 줄이 나온다. 목표치는 ppg≈6000, gsr≈1920.

## 2. BLE

- 기기 이름: `ASD-Wearable`
- Service `7a1e0001-5a1d-4c3b-9e2f-1b2c3d4e5f60`
- Data (notify) `7a1e0002-…`: 100 ms마다 158바이트 패킷 1개, 초당 약 1.6 KB
- Cmd (write) `7a1e0003-…`: 아래 명령을 텍스트로 보낸다
- MTU를 185 이상으로 잡아야 패킷이 한 번에 들어온다. 기기 쪽은 185를 요청한다.

### Data 패킷 (little-endian)

| 오프셋 | 타입 | 내용 |
|---|---|---|
| 0 | u8 | 버전 = 1 |
| 1 | u8 | 행 수 = 10 |
| 2 | u16 | seq (빠진 패킷 확인용) |
| 4 | u32 | 첫 행 t_ms (i번째 행은 t0 + 10·i ms) |
| 8 + 15·i | 행 i (15바이트) | |
| +0 | u32 | ppg_ir |
| +4 | i16 ×3 | ax, ay, az (mg 단위 = g×1000) |
| +10 | u16 | gsr_raw (0xFFFF = 없음) |
| +12 | i16 | ibi_ms (0 = 없음, 음수 = 잡음 의심) |
| +14 | u8 | event |

Python 파싱 예시:
```python
import struct
ver, n, seq, t0 = struct.unpack_from('<BBHI', data, 0)
for i in range(n):
    ppg, ax, ay, az, gsr, ibi, ev = struct.unpack_from('<IhhhHhB', data, 8 + 15 * i)
```

## 3. 명령 (시리얼에서 줄 단위 입력 또는 BLE Cmd write)

| 명령 | 동작 |
|---|---|
| `V3` | 진동 3초 (`V0.5`처럼 소수도 가능, `V0`은 정지) |
| `L1` / `L0` | LED 켜기 / 끄기 |
| `E2` | 다음 행에 event=2 표시 |
| `P0x3F` | MAX30102 IR LED 전류 변경 (0~255) |
| `C0` / `C1` | 시리얼 CSV 끄기 / 켜기 (BLE만 쓸 때) |
| `S` | 통계 즉시 출력 |
