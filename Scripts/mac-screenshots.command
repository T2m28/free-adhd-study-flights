#!/bin/zsh
# Capture isolated example windows. No desktop, user flight history or current location is read.
set -eu
cd "${0:A:h:h}"
output="${1:-docs/screenshots}"
mkdir -p "$output"
output="${output:A}"
work="$(mktemp -d "/private/tmp/lockedin-screenshots.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
source_dir=Sources/LockedInFlight
sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
compiler="$(xcrun --find swiftc)"
if [[ "$("$compiler" --version 2>&1)" == *"Swift version 6.1."* && -z "${SDKROOT:-}" && -d "${sdk:h}/MacOSX15.5.sdk" ]]; then
  sdk="${sdk:h}/MacOSX15.5.sdk"
fi
app="$work/Flight Screenshots.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Packaging/Info.plist "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.example.LockedInFlight.Screenshots' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable MacScreenshots' "$app/Contents/Info.plist"
# Swap the entry point, while leaving each production view unchanged.
mkdir -p "$work/Sources"
cp "$source_dir"/*.swift "$work/Sources/"
sed -i '' '/^@main$/d' "$work/Sources/LockedInFlightApp.swift"
cp "$source_dir"/Resources/{airports.json,runways.json,CabinWindowFrame.png} "$app/Contents/Resources/"
"$compiler" -O -swift-version 5 -parse-as-library -sdk "$sdk" -target "$(uname -m)-apple-macos14.0" \
  "$work"/Sources/*.swift Scripts/MacScreenshots.swift -o "$app/Contents/MacOS/MacScreenshots"
codesign --force --sign - "$app"
"$app/Contents/MacOS/MacScreenshots" "$output" -AppleLanguages '(en)' -AppleLocale en_US
