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
    "ProgramArguments": ["/usr/bin/open", "-g", str(app)],
    "RunAtLoad": True,
    "LimitLoadToSessionType": "Aqua",
}
# -j hides the app itself, including its nonactivating candidate panel.
# Recognize exactly the prior installer-owned settings, not custom jobs.
legacy_settings = dict(settings, ProgramArguments=["/usr/bin/open", "-g", "-j", str(app)])
def same_file(first, second):
    # Reading a file may update its access time. Compare identity and changes,
    # excluding access time, when checking that a legacy job is unchanged.
    attrs = ("st_dev", "st_ino", "st_mode", "st_uid", "st_size", "st_mtime_ns", "st_ctime_ns")
    return all(getattr(first, attr) == getattr(second, attr) for attr in attrs)

try:
    existing_stat = destination.lstat()
except FileNotFoundError:
    existing_stat = None
if existing_stat is not None:
    if not stat.S_ISREG(existing_stat.st_mode) or existing_stat.st_uid != os.getuid():
        raise SystemExit("Refusing to overwrite an unexpected seIME LaunchAgent.")
    # Refuse symlinks even if the entry changes after the lstat check.
    with os.fdopen(os.open(destination, os.O_RDONLY | os.O_NOFOLLOW), "rb") as current:
        opened_stat = os.fstat(current.fileno())
        if not same_file(opened_stat, existing_stat):
            raise SystemExit("The seIME LaunchAgent changed. Inspect it before installing.")
        current_settings = plistlib.load(current)
    if current_settings == settings:
        print("seIME is already registered to open at the next graphical login.")
        raise SystemExit(0)
    if current_settings != legacy_settings:
        raise SystemExit("A different seIME LaunchAgent already exists. Inspect it before installing.")

# Create the replacement in the same directory; never expose a partial plist.
with tempfile.NamedTemporaryFile(dir=agents, prefix=".seIME-login-", delete=False) as temp:
    temporary = Path(temp.name)
    try:
        plistlib.dump(settings, temp)
        temp.flush()
        os.fsync(temp.fileno())
        if existing_stat is None:
            # New installs must not overwrite a file created by another setup.
            os.link(temporary, destination)
        else:
            # Only migrate the unchanged, recognized legacy job.
            if not same_file(destination.lstat(), existing_stat):
                raise SystemExit("The seIME LaunchAgent changed. Inspect it before installing.")
            os.replace(temporary, destination)
    finally:
        temporary.unlink(missing_ok=True)
print("seIME is registered to open at the next graphical login.")
SEIME_PLIST
