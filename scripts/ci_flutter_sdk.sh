#!/usr/bin/env bash
# Download the official SDK while independent toolchains and Pub are restored.
# Do not expose it to later steps until the digest and Git revision both pass.
set -euo pipefail

state="${RUNNER_TEMP:?}/ci-flutter"
version=3.50.0
revision=ab2912035e160d9cad6306df307576da6128ebdb
case "${1:-}" in
  start)
    test "${FLUTTER_VERSION:-$version}" = "$version"
    case "$(uname -sm)" in
      'Linux x86_64')
        platform=linux
        arch=x64
        archive="flutter_linux_$version-stable.tar.xz"
        sha=6ea2d806fd57269ae783e6788e2a81fc26eaad782f1e0d0ff38623bb765ff9f5
        ;;
      'Darwin arm64')
        platform=macos
        arch=arm64
        archive="flutter_macos_arm64_${version}-stable.zip"
        sha=ed2d08a3e3c023e84cbe9316d21bd88fda6ee9552f90c1eb4da41a07c170fb35
        ;;
      *) echo "Unsupported runner: $(uname -sm)" >&2; exit 1 ;;
    esac
    mkdir "$state"
    echo "CI_PUB_CACHE_KEY=flutter-pub-$platform-stable-$version-$arch-$revision" >> "$GITHUB_ENV"
    (
      trap 'echo $? > "$state/result.tmp"; mv "$state/result.tmp" "$state/result"' EXIT
      cd "$state" || exit 1
      url="https://storage.googleapis.com/flutter_infra_release/releases/stable/$platform/$archive"
      if ! command -v aria2c >/dev/null || ! aria2c --quiet --max-tries=2 \
        --split=4 --max-connection-per-server=4 --file-allocation=none \
        --out="$archive" "$url"; then
        curl --fail --silent --show-error --location --retry 3 -o "$archive" "$url"
      fi
      echo "$sha  $archive" | shasum -a 256 -c -
      /usr/bin/tar -xf "$archive"
      test "$(git -C flutter rev-parse HEAD)" = "$revision"
      test -x flutter/bin/flutter
      rm -- "$archive"
    ) </dev/null >"$state/setup.log" 2>&1 &
    ;;
  wait)
    test -d "$state"
    while [[ ! -f "$state/result" ]]; do
      if (( SECONDS >= 540 )); then
        cat "$state/setup.log" >&2
        echo 'Timed out waiting for the verified Flutter SDK' >&2
        exit 1
      fi
      sleep 1
    done
    cat "$state/setup.log"
    test "$(cat "$state/result")" = 0
    echo "FLUTTER_ROOT=$state/flutter" >> "$GITHUB_ENV"
    echo "PUB_CACHE=$HOME/.pub-cache" >> "$GITHUB_ENV"
    echo "$state/flutter/bin" >> "$GITHUB_PATH"
    echo "$state/flutter/bin/cache/dart-sdk/bin" >> "$GITHUB_PATH"
    echo "$HOME/.pub-cache/bin" >> "$GITHUB_PATH"
    ;;
  *) echo 'Usage: ci_flutter_sdk.sh start|wait' >&2; exit 2 ;;
esac
