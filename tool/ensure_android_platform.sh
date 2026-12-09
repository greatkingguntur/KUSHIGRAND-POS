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

# Register the Supabase PKCE OAuth callback used by native Google sign-in.
python3 - <<'PY'
from pathlib import Path
manifest = Path('android/app/src/main/AndroidManifest.xml')
source = manifest.read_text()
callback = '''        <intent-filter>
            <action android:name="android.intent.action.VIEW" />
            <category android:name="android.intent.category.DEFAULT" />
            <category android:name="android.intent.category.BROWSABLE" />
            <data android:scheme="io.supabase.funtastik" android:host="login-callback" />
        </intent-filter>
'''
if 'io.supabase.funtastik' not in source:
    marker = '        </activity>'
    if source.count(marker) != 1:
        raise SystemExit('Could not uniquely locate Flutter MainActivity for OAuth callback')
    source = source.replace(marker, callback + marker, 1)
    manifest.write_text(source)
if 'android:scheme="io.supabase.funtastik" android:host="login-callback"' not in source:
    raise SystemExit('Native OAuth callback intent filter is missing or incorrect')
print('Verified Supabase Google OAuth deep-link callback')
PY
