#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Meltype Contributors
set -euo pipefail

# The installed input method and its engine are one app. Ask LaunchServices
# to open that app once at graphical login, without changing the input source
# or forcing a second instance if InputMethodKit already started it.
[[ "$EUID" != 0 ]] || { echo "Run seIME setup as the account that will use it (no sudo)." >&2; exit 1; }
python3 - <<'SEIME_PLIST'
import os
from pathlib import Path
import plistlib
import stat
import tempfile

home = Path.home()
app = home / "Library/Input Methods/seIME.app"
label = "io.github.klmn4117.inputmethod.seIME.login"
if app.is_symlink() or app.parent.is_symlink() or not os.access(app / "Contents/MacOS/seIME", os.X_OK):
    raise SystemExit("Cannot register login launch without the installed seIME.app.")
with (app / "Contents/Info.plist").open("rb") as info:
    if plistlib.load(info).get("CFBundleIdentifier") != "io.github.klmn4117.inputmethod.seIME":
        raise SystemExit("The installed application's bundle identifier is not seIME.")
agents = home / "Library/LaunchAgents"
if agents.is_symlink():
    raise SystemExit("Refusing to use a symbolic link for the LaunchAgents directory.")
agents.mkdir(exist_ok=True)
destination = agents / (label + ".plist")
settings = {
    "Label": label,
    "ProgramArguments": ["/usr/bin/open", "-g", "-j", str(app)],
    "RunAtLoad": True,
    "LimitLoadToSessionType": "Aqua",
}
try:
    existing_stat = destination.lstat()
except FileNotFoundError:
    existing_stat = None
if existing_stat is not None:
    if not stat.S_ISREG(existing_stat.st_mode) or existing_stat.st_uid != os.getuid():
        raise SystemExit("Refusing to overwrite an unexpected seIME LaunchAgent.")
    with destination.open("rb") as current:
        current_settings = plistlib.load(current)
    if current_settings != settings:
        raise SystemExit("A different seIME LaunchAgent already exists. Inspect it before installing.")
    print("seIME is already registered to open at the next graphical login.")
    raise SystemExit(0)

# Publish atomically without overwriting a file created by another setup.
with tempfile.NamedTemporaryFile(dir=agents, prefix=".seIME-login-") as temp:
    plistlib.dump(settings, temp)
    temp.flush()
    os.link(temp.name, destination)
print("seIME is registered to open at the next graphical login.")
SEIME_PLIST
