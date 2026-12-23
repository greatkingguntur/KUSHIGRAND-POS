#!/usr/bin/env bash
set -Eeuo pipefail

DEVICE="${ANDROID_SERIAL:-emulator-5554}"
ADB=(adb -s "$DEVICE")

echo "Waiting for Android device $DEVICE..."
adb -s "$DEVICE" wait-for-device

echo "Waiting for Android boot and Package Manager readiness..."
ready=0
for attempt in $(seq 1 180); do
  boot_completed="$("${ADB[@]}" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
  boot_animation="$("${ADB[@]}" shell getprop init.svc.bootanim 2>/dev/null | tr -d '\r' || true)"
  if [[ "$boot_completed" == "1" && "$boot_animation" == "stopped" ]] && "${ADB[@]}" shell pm list packages >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done

if [[ "$ready" -ne 1 ]]; then
  echo "Android Package Manager did not become ready within six minutes." >&2
  "${ADB[@]}" shell getprop || true
  "${ADB[@]}" logcat -d -t 500 || true
  exit 1
fi

echo "Android Package Manager is ready."
"${ADB[@]}" shell pm list packages | head -n 5
