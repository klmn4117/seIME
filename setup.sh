#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
install=0
case "$#:$*" in
  0:) ;;
  1:--install) install=1 ;;
  1:--repair-login-start) install=2 ;;
  1:--help|1:-h) printf '%s\n' 'Usage: bash setup.sh [--install | --repair-login-start]' 'Default: build and test only. --install: also install seIME.app and register launch at login; select the input source manually in macOS.' '--repair-login-start: update the existing installation login job without rebuilding or replacing seIME.app.'; exit 0 ;;
  *) printf '%s\n' 'Usage: bash setup.sh [--install | --repair-login-start]' >&2; exit 2 ;;
esac
root="$(cd "$(dirname "$0")" && pwd)"
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Apple Silicon macOS required." >&2; exit 1; }
if [[ "$install" == 2 ]]; then
  exec bash "$root/mac/OriginalIMETrial/register-login-start.sh"
fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Install Apple's Command Line Tools, then rerun this script." >&2
  exit 1
fi
export SEIME_BUILD_ROOT="${SEIME_BUILD_ROOT:-$root/.build}"
mkdir -p "$SEIME_BUILD_ROOT"
SEIME_BUILD_ROOT="$(cd "$SEIME_BUILD_ROOT" && pwd)"
build="$SEIME_BUILD_ROOT"
downloads="$build/downloads"
mkdir -p "$downloads"
get() {
  local url="$1" bits="$2" hash="$3" file="$4"
  if [[ ! -f "$file" ]]; then
    curl --proto '=https' --tlsv1.2 -fL --retry 2 --output "$file.part" "$url"
    [[ "$(shasum -a "$bits" "$file.part" | awk '{print $1}')" == "$hash" ]] || { echo "Hash mismatch: $url" >&2; exit 1; }
    mv "$file.part" "$file"
  else
    [[ "$(shasum -a "$bits" "$file" | awk '{print $1}')" == "$hash" ]] || { echo "Cached hash mismatch: $file" >&2; exit 1; }
  fi
}
if [[ -z "${DOTNET:-}" ]]; then
  export DOTNET="$build/dotnet-11.0.101/dotnet"
  if [[ ! -x "$DOTNET" ]]; then
    archive=dotnet-sdk-11.0.101-osx-arm64.tar.gz
    get "https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.101/$archive" 512 \
      17157f56307df0688f6c9fc0d1ef7904288b7c61b61a05c7cd046056aa22ba6421ab4b2f8dd9ad5baba7a4292e80f4a92e0f028c6c57b62d6853d285b5fdfbd1 \
      "$downloads/$archive"
    sdk_stage="$(mktemp -d "$build/sdk-stage.XXXXXX")"
    tar -xzf "$downloads/$archive" -C "$sdk_stage"
    mv "$sdk_stage" "$(dirname "$DOTNET")"
  fi
fi
if [[ -z "${SEIME_MOZC_DIR:-}" ]]; then
  export SEIME_MOZC_DIR="$build/mozc-1.8.0"
  if [[ ! -x "$SEIME_MOZC_DIR/meltype_mozc_helper" ]]; then
    archive=Meltype-1.8.0-mac.zip
    get "https://github.com/yksr-melt/Meltype/releases/download/v1.8.0/$archive" 256 \
      6e2c167c7f34bd6dd08ce5bfba79fa52aa9755426d2510a0ae6dff65472b305a "$downloads/$archive"
    mozc_stage="$(mktemp -d "$build/mozc-stage.XXXXXX")"
    prefix="Meltype-mac/Meltype.app/Contents/Resources/mozc"
    for item in meltype_mozc_helper MOZC-LICENSE.txt MOZC-CREDITS.html; do
      unzip -p "$downloads/$archive" "$prefix/$item" > "$mozc_stage/$item"
    done
    [[ "$(shasum -a 256 "$mozc_stage/meltype_mozc_helper" | awk '{print $1}')" == bc2bec06a917cf7a35c1506cfe68b9e9df53022f76686db18f80ba59f60e9f3f ]]
    chmod +x "$mozc_stage/meltype_mozc_helper"
    mv "$mozc_stage" "$SEIME_MOZC_DIR"
  fi
fi
if [[ "$install" == 0 ]]; then
  exec bash "$root/mac/OriginalIMETrial/build-release.sh"
fi
[[ "$EUID" != 0 ]] || { echo "Run seIME setup as the account that will use it (no sudo)." >&2; exit 1; }
dest="$HOME/Library/Input Methods"
installed="$dest/seIME.app"
if [[ -e "$installed" || -L "$installed" ]]; then
  echo "Refusing to replace existing seIME.app: $installed" >&2
  exit 1
fi
log="$(mktemp "$build/install-build.XXXXXX")"
bash "$root/mac/OriginalIMETrial/build-release.sh" | tee "$log"
app="$(sed -n 's/^VERIFIED_APP=//p' "$log")"
[[ "$app" == "$build"/release.*/seIME.app && -d "$app" && ! -L "$app" ]] || { echo "No verified seIME build found." >&2; exit 1; }
codesign --verify --deep --strict "$app"
if [[ -L "$dest" ]]; then
  echo "Refusing to use a symbolic link for the input-method directory." >&2
  exit 1
fi
mkdir -p "$dest"
stage="$(mktemp -d "$dest/.seIME-stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/seIME.app"
codesign --verify --deep --strict "$stage/seIME.app"
mv -n "$stage/seIME.app" "$dest/"
[[ ! -e "$stage/seIME.app" && -d "$installed" ]] || { echo "Existing input method was not replaced." >&2; exit 1; }
printf 'INSTALLED_APP=%s\n' "$installed"
bash "$root/mac/OriginalIMETrial/register-login-start.sh"
printf '%s\n' 'Select seIME in macOS Keyboard settings and grant Accessibility if needed. Existing input sources and profiles were not changed.'
