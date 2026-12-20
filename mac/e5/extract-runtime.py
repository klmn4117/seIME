#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Copy the pinned macOS/arm64 Node runtime slices without extracting other platforms."""
import pathlib
import shutil
import sys
import tarfile

archives, destination = map(pathlib.Path, sys.argv[1:])
ort = "bin/napi-v6/darwin/arm64"
always = {
    "onnxruntime-node": {"package.json", f"{ort}/libonnxruntime.1.22.0.dylib", f"{ort}/onnxruntime_binding.node"},
    "onnxruntime-common": {"package.json"},
    "tokenizers": {"LICENSE", "tokenizers.darwin-arm64.node"},
}
entry_points = {
    "onnxruntime-node": {"dist/index.js"},
    "onnxruntime-common": {"dist/cjs/index.js", "dist/cjs/package.json", "dist/esm/index.js"},
    "tokenizers": set(),
}

for name, required in always.items():
    seen = set()
    with tarfile.open(archives / f"{name}.tgz", mode="r|gz") as archive:
        for member in archive:
            raw = member.name
            if not raw.startswith("package/"):
                continue
            relative = pathlib.PurePosixPath(raw[len("package/"):])
            if relative.is_absolute() or ".." in relative.parts:
                raise SystemExit(f"Unsafe archive path in {name}")
            logical = relative.as_posix()
            root_notice = len(relative.parts) == 1 and relative.name.upper().startswith(("LICENSE", "NOTICE", "THIRDPARTY"))
            js = name.startswith("onnxruntime-") and relative.parts[:1] == ("dist",) and (
                relative.suffix == ".js" or relative.name == "package.json"
            )
            if not (logical in required or root_notice or js):
                continue
            if not member.isfile() or logical in seen:
                raise SystemExit(f"Non-regular or repeated runtime file in {name}: {logical}")
            target = destination / name / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(member) as source, target.open("xb") as output:
                shutil.copyfileobj(source, output)
            target.chmod(0o755 if member.mode & 0o111 else 0o644)
            seen.add(logical)
    if missing := (required | entry_points[name]) - seen:
        raise SystemExit(f"Missing runtime files in {name}: {', '.join(sorted(missing))}")
