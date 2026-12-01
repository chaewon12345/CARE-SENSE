#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v flutter >/dev/null 2>&1; then
  echo 'Flutter SDK를 찾을 수 없습니다. https://docs.flutter.dev/get-started/install 설치 후 다시 실행하세요.' >&2
  exit 1
fi
# Generate platform scaffolding without overwriting source code already provided.
backup=$(mktemp -d)
cp -R lib "$backup/lib"
cp -R test "$backup/test"
cp pubspec.yaml "$backup/pubspec.yaml"
flutter create --project-name care_sense --platforms=android,ios,macos,web --no-pub .
rm -rf lib test
cp -R "$backup/lib" lib
cp -R "$backup/test" test
cp "$backup/pubspec.yaml" pubspec.yaml
rm -rf "$backup"
python3 scripts/patch_platforms.py
flutter pub get
printf '\n준비 완료! 다음 명령으로 실행하세요:\n  flutter test\n  flutter run -d chrome   (Xcode 없을 때, macOS 12 등)\n  flutter run -d macos    (Xcode 있을 때)\n\n'
