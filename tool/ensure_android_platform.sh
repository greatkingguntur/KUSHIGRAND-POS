#!/usr/bin/env bash
set -euo pipefail

# The repository currently contains the Flutter/Dart application but no
# committed platform runner. Generate the official Android runner using the
# Flutter SDK selected by CI (or the developer's installed stable SDK).
if [[ ! -d android ]]; then
  flutter create \
    --platforms=android \
    --org=com.kushigrand \
    --project-name=pos \
    .
fi

# Add a small native bridge for Android's system boot counter. The counter
# changes after a device reboot but remains stable when the app is merely
# closed or its process is reclaimed by Android.
python3 - <<'PY'
from pathlib import Path

activity = Path("android/app/src/main/kotlin/com/kushigrand/pos/MainActivity.kt")
activity.parent.mkdir(parents=True, exist_ok=True)
activity.write_text("""package com.kushigrand.pos

import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "funtastik/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "getBootCount") {
                    result.success(
                        Settings.Global.getInt(
                            contentResolver,
                            Settings.Global.BOOT_COUNT,
                            -1
                        )
                    )
                } else {
                    result.notImplemented()
                }
            }
    }
}
""")
print(f"Installed Android boot-counter bridge: {activity}")
PY

# Keep the launcher label identical across Master, Billing, Waiter and Kitchen APKs.
python3 - <<'PY'
from pathlib import Path
import re

manifest = Path("android/app/src/main/AndroidManifest.xml")
source = manifest.read_text()
updated, count = re.subn(
    r'android:label="[^"]*"',
    'android:label="Funtastik POS™"',
    source,
    count=1,
)
if count != 1:
    raise SystemExit(f"Expected exactly one android:label in {manifest}, found {count}")
manifest.write_text(updated)
if 'android:label="Funtastik POS™"' not in updated:
    raise SystemExit("Android launcher label was not updated")
print("Android launcher name: Funtastik POS™")
PY

if [[ ! -f android/app/src/main/AndroidManifest.xml ]]; then
  echo "Android platform generation did not create AndroidManifest.xml" >&2
  exit 1
fi
