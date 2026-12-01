#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tools/verify_training_pipeline.py
python3 tools/live_model/test_step_filter.py
if command -v flutter >/dev/null 2>&1; then flutter test; else echo 'Flutter SDK 없음: Dart/Flutter 테스트는 Mac에서 실행해야 합니다.'; fi
