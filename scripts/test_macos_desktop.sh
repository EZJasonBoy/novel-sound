#!/usr/bin/env bash
set -euo pipefail

flutter pub get --enforce-lockfile
python3 scripts/test_verify_macos_bundle.py
flutter analyze --no-pub
flutter test --no-pub \
  test/desktop_platform_test.dart \
  test/desktop_detail_layout_test.dart \
  test/desktop_video_layout_test.dart
