#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Apple Silicon macOS required." >&2; exit 1; }
e5="$(cd "$(dirname "$0")" && pwd)"
target="${1:?Give an empty or nonexistent directory for the arm64 E5 runtime.}"
mkdir -p "$target"
target="$(cd "$target" && pwd)"
[[ -z "$(ls -A "$target")" ]] || { echo "E5 destination must be empty." >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/seime-e5.XXXXXX")"
trap 'rm -rf "$work"' EXIT
fetch() {
  local url="$1" bits="$2" hash="$3" file="$4"
  curl --proto '=https' --tlsv1.2 -fL --retry 2 --output "$file.part" "$url"
  [[ "$(shasum -a "$bits" "$file.part" | awk '{print $1}')" == "$hash" ]] || { echo "Hash mismatch: $url" >&2; exit 1; }
  mv "$file.part" "$file"
}
archive=node-v24.24.0-darwin-arm64
fetch "https://nodejs.org/dist/v24.24.0/$archive.tar.xz" 256 b44dda7ea8b483f634fc68905757ce3f75f20a52467d748a12dfc364eb605960 "$work/node.tar.xz"
tar -xJf "$work/node.tar.xz" -C "$work" "$archive/bin/node"
cp "$work/$archive/bin/node" "$target/node"

mkdir "$target/assets"
base=https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3
fetch "$base/onnx/model.onnx" 256 ca456c06b3a9505ddfd9131408916dd79290368331e7d76bb621f1cba6bc8665 "$target/assets/model.onnx"
fetch "$base/tokenizer.json" 256 0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39 "$target/assets/tokenizer.json"

# Read the same pinned upstream tarballs without running npm or extracting
# another platform's binaries. The temporary source archives are discarded.
while read -r name hash url; do
  case "$name" in onnxruntime-node|onnxruntime-common|tokenizers) ;; *) exit 1 ;; esac
  [[ "$url" == https://registry.npmjs.org/"$name"/-/* ]] || exit 1
  fetch "$url" 512 "$hash" "$work/$name.tgz"
done < "$e5/runtime-packages.sha512"
python3 "$e5/extract-runtime.py" "$work" "$target/node_modules"
