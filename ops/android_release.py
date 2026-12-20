#!/usr/bin/env python3
"""Validate and prepare a signed Funtastik Android production build."""
from __future__ import annotations
import argparse
import re
from pathlib import Path

APP_IDS = {
    "master": "com.kushigrand.pos",
    "billing": "com.kushigrand.billing",
    "waiter": "com.kushigrand.server",
    "kitchen": "com.kushigrand.kitchen",
    "hotel": "com.funtastik.hotel",
}

def version_from_pubspec(path: Path) -> str:
    match = re.search(r"(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$", path.read_text())
    if not match:
        raise SystemExit("pubspec.yaml must define version as MAJOR.MINOR.PATCH+BUILD.")
    return f"{match.group(1)}+{match.group(2)}"

def configure_gradle(app: str, gradle_path: Path) -> None:
    source = gradle_path.read_text()
    if source.count("android {") != 1:
        raise SystemExit("Expected exactly one android { } block in generated Gradle file.")
    if len(re.findall(r'(?m)^\s*applicationId\s*=\s*"[^"]+"', source)) != 1:
        raise SystemExit("Expected exactly one applicationId assignment.")
    source = re.sub(r'(?m)^(\s*)applicationId\s*=\s*"[^"]+"',
        lambda m: f'{m.group(1)}applicationId = "{APP_IDS[app]}"', source, count=1)
    if 'create("production")' in source:
        raise SystemExit("Production signing configuration already exists; refusing to duplicate it.")
    signing = """
    signingConfigs {
        create("production") {
            val keystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
                ?: error("ANDROID_KEYSTORE_PATH is required for production signing")
            storeFile = file(keystorePath)
            storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                ?: error("ANDROID_KEYSTORE_PASSWORD is required")
            keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                ?: error("ANDROID_KEY_ALIAS is required")
            keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
                ?: error("ANDROID_KEY_PASSWORD is required")
        }
    }
"""
    source = source.replace("android {", "android {\n" + signing, 1)
    release = re.search(r'(?s)(buildTypes\s*\{.*?release\s*\{)(.*?)(\n\s*\})', source)
    if not release:
        raise SystemExit("Could not locate generated release buildType; refusing unsafe signing edits.")
    block = release.group(2)
    block = re.sub(r'signingConfig\s*=\s*signingConfigs\.getByName\("[^"]+"\)',
        'signingConfig = signingConfigs.getByName("production")', block)
    if "signingConfig" not in block:
        block += '\n            signingConfig = signingConfigs.getByName("production")\n'
    source = source[:release.start(2)] + block + source[release.end(2):]
    gradle_path.write_text(source)
    verified = gradle_path.read_text()
    if f'applicationId = "{APP_IDS[app]}"' not in verified or 'signingConfigs.getByName("production")' not in verified:
        raise SystemExit("Generated Gradle file did not retain the expected ID and signing configuration.")
    print(f"Configured {app}: {APP_IDS[app]} with production signing.")

def main() -> None:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("validate-version")
    configure = sub.add_parser("configure-gradle")
    configure.add_argument("--app", choices=sorted(APP_IDS), required=True)
    configure.add_argument("--gradle", type=Path, default=Path("android/app/build.gradle.kts"))
    args = parser.parse_args()
    if args.command == "validate-version":
        print(f"Validated Funtastik version: {version_from_pubspec(Path('pubspec.yaml'))}")
    else:
        configure_gradle(args.app, args.gradle)

if __name__ == "__main__":
    main()
