# CARE:SENSE

**성신여자대학교 피지컬 AIoT 창의융합 메이커톤 2등 수상**

자폐아동 이상행동 예측 웨어러블 프로젝트



| 폴더 | 내용 | 개발 환경 |
|---|---|---|
| `firmware/` | ESP32 웨어러블 펌웨어 (센서 수집 + BLE 전송) | PlatformIO (VS Code) |
| `app/` | 보호자용 모바일 앱 | Flutter |

## 하드웨어

| 부품 | 용도 | 샘플링 |
|---|---|---|
| ESP32 DevKit (esp32dev) | 메인 MCU, BLE 통신 | – |
| MAX30102 | PPG 심박 (IBI → HR/HRV) | 100 Hz |
| MPU6050 | 3축 가속도 (±8g, 움직임 감지) | 100 Hz |
| GSR 센서 (GPIO34 ADC) | 피부전도도 (EDA, µS 변환) | 32 Hz |
| 진동모터 / LED | 착용자·보호자 피드백 | – |

- 센서 샘플링은 FreeRTOS 태스크와 하드웨어 타이머로, 출력(시리얼/BLE)과 분리해서 처리
- BLE Notify로 100 ms마다 158바이트 바이너리 패킷 전송 (프로토콜: [`app/docs/HW_BLE_PROTOCOL.md`](app/docs/HW_BLE_PROTOCOL.md))
- 시리얼 CSV(115200 baud) 동시 출력

## AI 모델

Python(scikit-learn)으로 학습한 뒤 JSON으로 내보내고, Flutter 앱 안에서 직접 추론합니다(서버 불필요).

| 모델 | 알고리즘 | 역할 |
|---|---|---|
| 실측 변화 감지 | Isolation Forest | 착용자별 5분 기준선 대비 30초 창 이상치 점수 → 45초 지속 시 보호자 알림 |
| 5분 내 이상행동 예측 (데모) | Gradient Boosting | 전조 신호로 이상행동 발생 전 미리 알림 |

- 입력 특징: HR/HRV, EDA(피부전도도), 가속도 RMS
- 학습 데이터: 합성(가상) 아동 생체신호 데이터 — 임상 데이터 아님
- 모델 설명과 한계: [`app/docs/MODEL_CARD_KO.md`](app/docs/MODEL_CARD_KO.md), [`app/docs/LIVE_MODEL_KO.md`](app/docs/LIVE_MODEL_KO.md)

> ⚠️ 비임상 시제품입니다. 실제 자폐아동 대상 임상 검증은 하지 않았습니다.

## 기술 스택
- **Firmware:** C++ (Arduino framework), PlatformIO, SparkFun MAX3010x, Adafruit MPU6050, ESP32 BLE
- **App:** Flutter (Dart), flutter_blue_plus
- **ML:** Python, scikit-learn, NumPy, joblib

## 펌웨어 빌드
VS Code에서 `firmware/` 폴더를 열고 PlatformIO로 Build / Upload

## 앱 실행
```bash
cd app
flutter pub get
flutter run
```

자세한 앱 설명은 [`app/README.md`](app/README.md) 참고.
