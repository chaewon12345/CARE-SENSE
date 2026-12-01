# CARE:SENSE

자폐아동 이상행동 예측 웨어러블 프로젝트

| 폴더 | 내용 | 개발 환경 |
|---|---|---|
| `firmware/` | ESP32 웨어러블 펌웨어 (센서 수집 + BLE 전송) | PlatformIO (VS Code) |
| `app/` | 보호자용 모바일 앱 | Flutter |

## 펌웨어 빌드
VS Code에서 `firmware/` 폴더를 열고 PlatformIO로 Build / Upload

## 앱 실행
```bash
cd app
flutter pub get
flutter run
```

자세한 앱 설명은 [`app/README.md`](app/README.md) 참고.
