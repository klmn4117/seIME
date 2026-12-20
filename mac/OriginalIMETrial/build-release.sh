#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
mac="$root/mac"
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Apple Silicon macOS required." >&2; exit 1; }
: "${DOTNET:=dotnet}"
: "${SEIME_BUILD_ROOT:=$root/.build}"
mkdir -p "$SEIME_BUILD_ROOT"
build="$(cd "$SEIME_BUILD_ROOT" && pwd)"
out="$(mktemp -d "$build/release.XXXXXX")"
app="$out/seIME.app"
resources="$app/Contents/Resources"
: "${SEIME_MOZC_DIR:=$root/native/mozc/bin/mac}"
: "${SEIME_E5_RUNTIME:=$build/e5-runtime-arm64}"
if [[ ! -x "$SEIME_MOZC_DIR/meltype_mozc_helper" ]]; then
  bash "$root/native/mozc/build-mozc-helper.sh" "$build/mozc-src"
fi
if [[ ! -x "$SEIME_E5_RUNTIME/node" ]]; then
  e5_stage="$(mktemp -d "$build/e5-stage.XXXXXX")"
  bash "$mac/e5/prepare-runtime.sh" "$e5_stage"
  [[ ! -e "$SEIME_E5_RUNTIME" ]] || { echo "E5 destination already exists: $SEIME_E5_RUNTIME" >&2; exit 1; }
  mv "$e5_stage" "$SEIME_E5_RUNTIME"
fi
[[ ! -e "$SEIME_MOZC_DIR/MOZC-UT.json" ]] || { echo "Only standard Mozc may be bundled." >&2; exit 1; }
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$resources/mozc/e5" "$out/smoke" "$out/swift-cache"
cp "$SEIME_MOZC_DIR/"{meltype_mozc_helper,MOZC-LICENSE.txt,MOZC-CREDITS.html} "$resources/mozc/"
runtime="$resources/mozc/e5"
cp "$SEIME_E5_RUNTIME/node" "$runtime/node"
ditto "$SEIME_E5_RUNTIME/node_modules" "$runtime/node_modules"
mkdir "$runtime/assets"
cp "$SEIME_E5_RUNTIME/assets/"{model.onnx,tokenizer.json} "$runtime/assets/"
cp "$mac/e5/worker.mjs" "$runtime/worker.mjs"
ditto "$mac/e5/licenses" "$runtime/licenses"
cp "$root/"{LICENSE,NOTICE.md,THIRD-PARTY-NOTICES.md} "$root/docs/SEIME_SEED_VOCABULARY.md" "$resources/"
mkdir -p "$resources/licenses"
cp "$root/licenses/benizara-LICENSE.txt" "$resources/licenses/"
for lang in ja en; do
  mkdir -p "$resources/$lang.lproj"
  cp "$mac/Resources/$lang.lproj/InfoPlist.strings" "$resources/$lang.lproj/"
  plutil -lint "$resources/$lang.lproj/InfoPlist.strings"
done
cp "$mac/Resources/"{seIME.icns,seIME-mode.tiff} "$resources/"
cp "$mac/Resources/Info.plist" "$app/Contents/Info.plist"
python3 - "$runtime" <<'PY'
import pathlib, sys, hashlib
root = pathlib.Path(sys.argv[1]).resolve()
for name, expected in {
    'model.onnx':'ca456c06b3a9505ddfd9131408916dd79290368331e7d76bb621f1cba6bc8665',
    'tokenizer.json':'0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39',
}.items():
    digest=hashlib.sha256()
    with (root / 'assets' / name).open('rb') as f:
        for block in iter(lambda: f.read(1024*1024), b''):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise SystemExit(f'E5 asset checksum mismatch: {name}')
# Any injected stage must be the same darwin/arm64 dependency slice.
modules = root/'node_modules'
expected_packages = {'onnxruntime-common', 'onnxruntime-node', 'tokenizers'}
if {p.name for p in modules.iterdir()} != expected_packages:
    raise SystemExit('Unexpected packages in macOS E5 runtime')
expected_native = {
    'onnxruntime-node/bin/napi-v6/darwin/arm64/onnxruntime_binding.node',
    'onnxruntime-node/bin/napi-v6/darwin/arm64/libonnxruntime.1.22.0.dylib',
    'tokenizers/tokenizers.darwin-arm64.node',
}
actual_native = set()
for p in root.rglob('*'):
    if p.is_symlink():
        raise SystemExit('E5 runtime must not contain symlinks')
    if p.is_file() and (
        p.suffix.lower() in ('.node', '.dylib', '.dll', '.exe', '.wasm', '.so', '.a', '.lib')
        or '.so.' in p.name
    ):
        actual_native.add(p.relative_to(modules).as_posix())
if actual_native != expected_native:
    raise SystemExit('Unexpected native files in macOS E5 runtime')
PY
[[ "$(lipo -archs "$resources/mozc/meltype_mozc_helper")" == arm64 ]] || { echo "Arm64 Mozc helper required." >&2; exit 1; }
"$runtime/node" --check "$runtime/worker.mjs"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
"$DOTNET" publish "$mac/OriginalIMETrial/Native/OriginalIMENative.csproj" \
  -c Release -r osx-arm64 -p:PublishAot=true -p:NativeLib=Shared -o "$out/native"
cp "$out/native/libOriginalIMENative.dylib" "$app/Contents/Frameworks/OriginalIMENative.dylib"
# Use the exact runtime pack resolved by NativeAOT, including with a different
# NuGet cache location. Don't substitute notices from the broader SDK.
python3 - "$mac/OriginalIMETrial/Native/obj/project.assets.json" "$resources/licenses/dotnet" <<'PY_AOT_NOTICE'
import json, pathlib, re, shutil, sys
assets = json.loads(pathlib.Path(sys.argv[1]).read_text())
out = pathlib.Path(sys.argv[2])
name = 'microsoft.netcore.app.runtime.nativeaot.osx-arm64'
versions = set()
for framework in assets['project']['frameworks'].values():
    for package in framework.get('downloadDependencies', []):
        if package['name'].lower() != name: continue
        m = re.fullmatch(r'\[([^,]+),\s*([^\]]+)\]', package['version'])
        if m and m[1] == m[2]: versions.add(m[1])
if len(versions) != 1:
    raise SystemExit('Cannot identify the exact .NET NativeAOT runtime for license notices.')
version = versions.pop()
for folder in assets['packageFolders']:
    pack = pathlib.Path(folder) / name / version
    if (pack/'LICENSE.TXT').is_file() and (pack/'THIRD-PARTY-NOTICES.TXT').is_file():
        out.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(pack/'LICENSE.TXT', out/'LICENSE.txt')
        shutil.copyfile(pack/'THIRD-PARTY-NOTICES.TXT', out/'ThirdPartyNotices.txt')
        print(f'NativeAOT runtime notices: {version}')
        break
else:
    raise SystemExit('NativeAOT runtime license and third-party notices are missing.')
PY_AOT_NOTICE
export MACOSX_DEPLOYMENT_TARGET=14.0
swiftc -target arm64-apple-macos14.0 -swift-version 5 -D ORIGINALIME_VERIFIED_WEB -module-cache-path "$out/swift-cache" \
  "$mac/OriginalIMETrial/Launcher/main.swift" "$mac/OriginalIMETrial/InputGate.swift" \
  "$mac/Sources/MeltypeIME/KeyMapping.swift" "$mac/Sources/MeltypeIME/CompositionPanel.swift" \
  "$mac/OriginalIMETrial/Types.swift" \
  -framework Security -framework AppKit -framework InputMethodKit -framework Carbon -framework ApplicationServices \
  -o "$app/Contents/MacOS/seIME"
plutil -lint "$app/Contents/Info.plist"
python3 - "$app" <<'PY'
import pathlib, plistlib, sys
p=pathlib.Path(sys.argv[1])/'Contents'; d=plistlib.loads((p/'Info.plist').read_bytes())
mode=d['CFBundleIdentifier']+'.Japanese'
m=d['ComponentInputModeDict']['tsInputModeListKey'][mode]
assert d['CFBundleExecutable']=='seIME' and d['InputMethodConnectionName']==d['CFBundleIdentifier']+'_Connection'
assert d['CFBundleIconFile']=='seIME.icns'
assert d['tsInputMethodIconFileKey']==m['tsInputModeMenuIconFileKey']==m['tsInputModeAlternateMenuIconFileKey']=='seIME-mode.tiff'
for icon in (d['CFBundleIconFile'],m['tsInputModeMenuIconFileKey']):
    assert (p/'Resources'/icon).is_file()
PY
while IFS= read -r -d '' payload; do
  kind="$(file -b "$payload")"
  case "$kind" in
    ELF*|PE32*|WebAssembly*) echo "Non-macOS executable payload: $payload" >&2; exit 1 ;;
  esac
  if [[ "$kind" == *Mach-O* ]]; then
    [[ "$(lipo -archs "$payload")" == arm64 ]] || { echo "Non-arm64 code: $payload" >&2; exit 1; }
    if ! codesign --verify --strict "$payload" 2>/dev/null; then
      codesign --force --sign - "$payload"
    fi
  fi
done < <(find "$app" -type f -print0)
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
TMPDIR="$out/smoke" "$app/Contents/MacOS/seIME" --smoke-test
printf '%s\n' '{"id":"build-check","texts":["テスト用の入力です。"]}' \
  | "$runtime/node" "$runtime/worker.mjs" \
  | python3 -c 'import json, math, sys; r=json.load(sys.stdin); v=r["vectors"][0]; assert r["id"] == "build-check" and len(v)==384 and math.isclose(sum(x*x for x in v),1,abs_tol=0.001); print("E5: 384-dimensional offline smoke passed")'
printf 'VERIFIED_APP=%s\n' "$app"
