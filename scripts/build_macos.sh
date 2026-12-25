#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
arch="${1:-universal}"
case "$arch" in x64) slices=(x86_64);; arm64) slices=(arm64);; universal) slices=(x86_64 arm64);; *) echo 'Usage: build_macos.sh [x64|arm64|universal]' >&2; exit 2;; esac
if [[ "$(uname -s)" != Darwin ]]; then echo 'Build on macOS with Xcode and CocoaPods.' >&2; exit 1; fi
cd "$ROOT"
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
if [[ "${sdk_version%%.*}" -lt 26 ]]; then
  echo 'connectivity_plus requires macOS SDK 26 or newer. Select Xcode 26+ with DEVELOPER_DIR or xcode-select.' >&2
  exit 1
fi
xcodebuild -version
echo "macOS SDK: $sdk_version"
flutter pub get --enforce-lockfile
revision=$(git rev-parse HEAD 2>/dev/null || true)
flutter build macos --release --no-pub \
  --dart-define="FQAPP_BUILD_CHANNEL=${FQAPP_BUILD_CHANNEL:-local}" \
  --dart-define="FQAPP_BUILD_SHA=$revision" \
  --dart-define="FQAPP_VPS_HMAC_SECRET=${FQAPP_VPS_HMAC_SECRET:-}"
source_app="$ROOT/build/macos/Build/Products/Release/fqapp.app"
[[ -d "$source_app" ]] || { echo 'Flutter app bundle missing' >&2; exit 1; }
mkdir -p dist
app="$ROOT/dist/fqapp-macos-$arch.app"
[[ ! -e "$app" ]] || { echo "Remove the previous output first: $app" >&2; exit 1; }
ditto "$source_app" "$app"
# Retain the exact list of framework binaries found during the slice check.
# Signing later uses this list without scanning every bundled resource again.
framework_binaries=()
# Each artifact must contain only the requested slices, including native plugins.
while IFS= read -r -d '' binary; do
  kind=$(file -b "$binary")
  if [[ "$kind" == *Mach-O* ]]; then
    if [[ "$binary" == "$app/Contents/Frameworks/"* ]]; then
      framework_binaries+=("$binary")
    fi
    lipo "$binary" -verify_arch "${slices[@]}"
    if [[ "$arch" != universal && "$(lipo -archs "$binary")" == *' '* ]]; then
      lipo "$binary" -thin "${slices[0]}" -output "$binary.thin"
      chmod "$(stat -f %Lp "$binary")" "$binary.thin"
      mv "$binary.thin" "$binary"
    fi
  fi
done < <(find "$app/Contents" -type f -print0)
[[ -f "$app/Contents/Frameworks/libfqapi_core.dylib" ]] || { echo 'Precompiled core missing' >&2; exit 1; }
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp MACOS.md "$app/Contents/Resources/MACOS.md"
# Thinning invalidates existing signatures. Sign code inside each bundle
# first, then sign the enclosing bundles. App entitlements belong to Runner.
for binary in "${framework_binaries[@]}"; do
  codesign --force --sign - --timestamp=none "$binary"
done
while IFS= read -r -d '' bundle; do
  codesign --force --sign - --timestamp=none "$bundle"
done < <(find "$app/Contents/Frameworks" -depth -type d \
  \( -name '*.framework' -o -name '*.app' -o -name '*.xpc' -o -name '*.bundle' \) -print0)
codesign --force --sign - --timestamp=none --entitlements macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
# Both operations only read the signed bundle. Keep the archive private
# until the bundle checks and the archive writer have both succeeded.
archive="$ROOT/dist/fqapp-macos-$arch.zip"
staging=$(mktemp -d "$ROOT/dist/.macos-package.XXXXXX")
trap 'rm -f -- "$staging/app.zip"; rmdir "$staging"' EXIT
python3 scripts/verify_macos_bundle.py "$app" "$arch" &
verify_pid=$!
pack_status=0
ditto -c -k --sequesterRsrc --keepParent "$app" "$staging/app.zip" || pack_status=$?
wait "$verify_pid"
if (( pack_status != 0 )); then exit "$pack_status"; fi
mv "$staging/app.zip" "$archive"
shasum -a 256 "$archive" > "$archive.sha256"
echo "Built $archive"
