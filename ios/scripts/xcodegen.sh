#!/usr/bin/env bash
set -euo pipefail

# The same verified universal vendor binary on Intel GitHub and Apple Silicon
# Codemagic. Never use a machine's unpinned preinstalled/Homebrew executable.
tool_temp="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
archive="$tool_temp/twildiary-xcodegen-2.46.0.zip"
curl --fail --location --retry 3 --retry-all-errors --connect-timeout 20 --max-time 120 --silent --show-error \
  https://github.com/yonaskolb/XcodeGen/releases/download/2.46.0/xcodegen.zip --output "$archive"
printf '%s  %s\n' 4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806 "$archive" | shasum -a 256 --check -
tools_dir="$(mktemp -d "$tool_temp/twildiary-xcodegen.XXXXXX")"
unzip -q "$archive" -d "$tools_dir"
"$tools_dir/xcodegen/bin/xcodegen" --version
"$tools_dir/xcodegen/bin/xcodegen" generate --spec ios/project.yml

# AetherEngine (JellySpace's player) is fetched into the same folder every build uses, then one
# expression Xcode 26.6 can't type-check is patched (see ios/tools/patch-aetherengine.py).
xcodebuild -resolvePackageDependencies -project ios/TwilDiary.xcodeproj -scheme TwilDiary   -clonedSourcePackagesDirPath "$PWD/ios/.spm"
python3 ios/tools/patch-aetherengine.py "$PWD/ios/.spm"

# SwiftPM links the static Cast binary but leaves its resource bundles in the
# xcframework. Stage the assets from the pinned SDK for Copy Bundle Resources.
cast_sdk="$PWD/ios/.spm/artifacts/google-cast-ios-sdk/GoogleCastStaticBinary/GoogleCast.xcframework/ios-arm64/GoogleCast.framework"
cast_resources="$PWD/ios/.spm/TwilDiaryCastResources"
test -d "$cast_sdk/GoogleCastUIResources.bundle"
test -d "$cast_sdk/GoogleCastCoreResources.bundle"
mkdir -p "$cast_resources"
rsync -a --delete --include='/*.bundle/' --include='/*.bundle/**' --exclude='*' "$cast_sdk/" "$cast_resources/"
cp "$cast_sdk/PrivacyInfo.xcprivacy" "$cast_resources/GoogleCastCoreResources.bundle/"
"$tools_dir/xcodegen/bin/xcodegen" generate --spec ios/project.yml
