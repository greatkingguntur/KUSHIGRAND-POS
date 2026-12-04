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
