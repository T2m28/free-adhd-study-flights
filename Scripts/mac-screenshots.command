#!/bin/zsh
# Render the production views against generated example flights without opening the real app.
set -eu
cd "${0:A:h:h}"
output="${1:-docs/screenshots}"
mkdir -p "$output"
output="${output:A}"
work="$(mktemp -d "${TMPDIR:-/tmp}/lockedin-screenshots.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
source_dir=Sources/LockedInFlight
sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
compiler="$(xcrun --find swiftc)"
if [[ "$("$compiler" --version 2>&1)" == *"Swift version 6.1."* && -z "${SDKROOT:-}" && -d "${sdk:h}/MacOSX15.5.sdk" ]]; then
  sdk="${sdk:h}/MacOSX15.5.sdk"
fi
# Use the capture harness as the executable's entry point. Production sources are unchanged.
sed '/^@main$/d' "$source_dir/LockedInFlightApp.swift" > "$work/LockedInFlightApp.swift"
sources=("$source_dir"/*.swift)
sources=("${(@)sources:#*/LockedInFlightApp.swift}")
cp "$source_dir"/Resources/{airports.json,runways.json,Earth.jpg,CabinWindowFrame.png} "$work/"
"$compiler" -O -swift-version 5 -parse-as-library -sdk "$sdk" -target "$(uname -m)-apple-macos14.0" \
  "$work/LockedInFlightApp.swift" "${sources[@]}" Scripts/MacScreenshots.swift -o "$work/MacScreenshots"
"$work/MacScreenshots" "$output" -AppleLanguages '(en)' -AppleLocale en_US
