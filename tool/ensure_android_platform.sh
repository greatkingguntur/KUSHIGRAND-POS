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

if [[ ! -f android/app/src/main/AndroidManifest.xml ]]; then
  echo "Android platform generation did not create AndroidManifest.xml" >&2
  exit 1
fi
