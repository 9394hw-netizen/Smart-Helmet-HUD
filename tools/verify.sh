#!/usr/bin/env bash
# 在公開副本根目錄執行，任何一項失敗即停止。
set -euo pipefail
cd "$(dirname "$0")/.."
export SMART_HELMET_PUBLIC_BUILD=1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for suite in test_firmware_v4 alarm_scenarios; do
  c++ -std=c++17 -Ifirmware/SmartHelmet_HUD_BLE_v4 "firmware/tests/$suite.cpp" -o "$tmp/$suite"
  "$tmp/$suite"
done
dart analyze relay_server/bin/relay_server.dart
cd smart_helmet_app
flutter pub get "$@"
flutter analyze --no-pub
flutter test --no-pub -r compact
