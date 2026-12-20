#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Meltype Contributors
# Adapted for seIME's standard Mozc build on Apple Silicon.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mozc="${1:?Specify a disposable checkout for the pinned Mozc source}"
cache="${2:-}"
commit="$(tr -d '[:space:]' < "$here/MOZC_COMMIT")"
[[ "$(uname -sm)" == "Darwin arm64" ]] || { echo "Apple Silicon macOS required." >&2; exit 1; }
out="$here/bin/mac"
bazel_config=oss_macos

# src の有無ではなく .git で見る (GitHub Actions のキャッシュが src/third_party_cache だけを先に戻すため)。
if [[ ! -d "$mozc/.git" ]]; then
    mkdir -p "$mozc"
    git -C "$mozc" init -q
    git -C "$mozc" remote add origin https://github.com/google/mozc.git
    git -C "$mozc" fetch -q --depth 1 origin "$commit"
    git -C "$mozc" checkout -q FETCH_HEAD
    git -C "$mozc" submodule update -q --init --recursive --depth 1
fi
[[ "$(git -C "$mozc" rev-parse HEAD)" == "$commit" ]] || { echo "Mozc revision does not match MOZC_COMMIT." >&2; exit 1; }
src="$mozc/src"

mkdir -p "$out"

# ヘルパーは、ほかの日本語入力の品詞名を Mozc の品詞に読み替えるのに、Mozc の辞書の取り込み (user_dictionary_importer) を使う。
# 取り込みは Mozc の設定画面だけに公開されているので、visibility に converter パッケージを足す。
# 目印は取り込みだけにある textual_hdrs = [":pos_map"] の次の visibility。同じ書き換えを Build-MozcHelper.ps1 も行う。
dictionary_rules="$src/dictionary/BUILD.bazel"
perl -0pi -e 's/(textual_hdrs = \[":pos_map"\],\n( *)visibility = \[\n)(?!\2    "\/\/converter:__pkg__",)/$1$2    "\/\/converter:__pkg__",\n/' "$dictionary_rules"
if ! perl -0ne 'exit(/textual_hdrs = \[":pos_map"\],\n *visibility = \[\n *"\/\/converter:__pkg__",/ ? 0 : 1)' "$dictionary_rules"; then
    echo "エラー: $dictionary_rules の取り込みの visibility に converter を足せませんでした (Mozc の BUILD.bazel の形が変わった可能性があります)。" >&2
    exit 1
fi

# ヘルパーのソースと BUILD の定義を Mozc の converter パッケージに入れる (エンジンを使えるのがこのパッケージのため)。
# 前に足した定義は消してから足す (BUILD.fragment の変更を反映する。Build-MozcHelper.ps1 と同じ)。
cp "$here/meltype_mozc_helper.cc" "$src/converter/"
git -C "$mozc" checkout -q HEAD -- src/converter/BUILD.bazel
printf '\n%s\n' "$(cat "$here/BUILD.fragment")" >> "$src/converter/BUILD.bazel"

cd "$src"
# Bazelisk が取ってくる Bazel を BAZEL_SHA256 の SHA-256 で確かめる
bazel_version="$(sed -n 's/^USE_BAZEL_VERSION=//p' .bazeliskrc)"
bazel_file="bazel-$bazel_version-darwin-arm64"
BAZELISK_VERIFY_SHA256="$(awk -v file="$bazel_file" '$2 == file { print $1 }' "$here/BAZEL_SHA256")"
if [[ -z "$BAZELISK_VERIFY_SHA256" ]]; then
    echo "エラー: $here/BAZEL_SHA256 に $bazel_file の SHA-256 がありません (Mozc の Bazel の版が変わったら、BAZEL_SHA256 の先頭のコメントに従って足してください)。" >&2
    exit 1
fi
export BAZELISK_VERIFY_SHA256
options=(build //converter:meltype_mozc_helper --config "$bazel_config" --config release_build)
# 最低の macOS を Meltype.app (mac/Resources/Info.plist の LSMinimumSystemVersion) に合わせる (指定しないと、ビルドした Mac の SDK の版になる)
options+=(--macos_minimum_os=14.0)
options+=("--downloader_config=$here/bazel-downloader.cfg")
[[ -n "$cache" ]] && options+=("--disk_cache=$cache")
"${BAZEL:-bazelisk}" "${options[@]}"

cp -f bazel-bin/converter/meltype_mozc_helper "$out/"
# Bazel の出力は読み取り専用なので、上書きできるようにする。
chmod u+w,a+x "$out/meltype_mozc_helper"
cp -f data/installer/credits_en.html "$out/MOZC-CREDITS.html"
cp -f "$mozc/LICENSE" "$out/MOZC-LICENSE.txt"
echo "作成しました: $out/meltype_mozc_helper"
