#!/bin/zsh
set -eu
cd "${0:A:h}"
source_dir="Sources/LockedInFlight"
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/lockedinflight.XXXXXXXX")"
trap 'rm -rf "$build_dir"' EXIT
sdk_path="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
swift_compiler="$(xcrun --find swiftc)"
# Some Command Line Tools installations contain SDKs from multiple toolchains.
compatible_sdk="${sdk_path:h}/MacOSX15.5.sdk"
swift_version="$("$swift_compiler" --version 2>&1)"
if [[ "$swift_version" == *"Swift version 6.1."* && -d "$compatible_sdk" && -z "${SDKROOT:-}" ]]; then
  sdk_path="$compatible_sdk"
fi
common_flags=(-O -swift-version 5 -parse-as-library -sdk "$sdk_path")
compiler_flags=("${common_flags[@]}" -target "$(uname -m)-apple-macos14.0")
copy_resources() {
  cp "$source_dir"/Resources/{airports.json,runways.json,Earth.jpg,CabinWindowFrame.png} "$1/"
}

if [[ "${1:-}" == --test ]]; then
  test_apple_maps=false
  case "${2:-}" in
    --apple-maps) test_apple_maps=true ;;
    "") ;;
    *) print -u2 "Unknown test option: $2"; exit 2 ;;
  esac
  run_check() {
    local check="$1"
    shift
    print "Running $check…"
    "$swift_compiler" "${compiler_flags[@]}" "$@" "Tests/$check.swift" -o "$build_dir/$check"
    if [[ "$check" == LocalMapCheck && "$test_apple_maps" == true ]]; then
      "$build_dir/$check" --switch
    else
      "$build_dir/$check"
    fi
  }
  copy_resources "$build_dir"
  model_sources=("$source_dir"/{AirRouteGeometry,FlightModel}.swift)
  run_check ModelCheck "${model_sources[@]}"
  run_check FlightAudioCheck "${model_sources[@]}" "$source_dir/FlightAudio.swift"
  run_check LocalMapCheck "${model_sources[@]}" "$source_dir"/{WindowLookGesture,FlightMap,FlightLogRouteMap,OfflineGlobe}.swift
  exit 0
fi

bundle="$build_dir/Locked In Flight.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
if [[ "${1:-}" == --universal ]]; then
  shift
  for arch in arm64 x86_64; do
    "$swift_compiler" "${common_flags[@]}" -target "$arch-apple-macos14.0" -module-name LockedInFlight "$source_dir"/*.swift -o "$build_dir/app-$arch"
  done
  xcrun lipo -create "$build_dir/app-arm64" "$build_dir/app-x86_64" -output "$bundle/Contents/MacOS/LockedInFlight"
else
  "$swift_compiler" "${compiler_flags[@]}" -module-name LockedInFlight "$source_dir"/*.swift -o "$bundle/Contents/MacOS/LockedInFlight"
fi
cp Packaging/Info.plist "$bundle/Contents/"
cp Packaging/AppIcon.icns "$bundle/Contents/Resources/"
copy_resources "$bundle/Contents/Resources"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
destination="${1:-Locked In Flight.app}"
if [[ -e "$destination" ]]; then
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$destination/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$bundle_id" == studio.lockedinflight.mac ]] || { print -u2 "Another app already exists at the destination."; exit 1; }
fi
/usr/bin/rsync -a --delete "$bundle/" "$destination/"
# A File Provider can reattach FinderInfo at any time. Compare the entire exported
# tree to the strictly verified local bundle and check its resource seal in place.
if /usr/bin/xattr -p 'com.apple.fileprovider.fpfs#P' "$destination" >/dev/null 2>&1; then
  /usr/bin/diff -qr "$bundle" "$destination"
  codesign --verify "$destination"
else
  codesign --verify --strict "$destination"
fi
print "Built: ${destination:A}"
