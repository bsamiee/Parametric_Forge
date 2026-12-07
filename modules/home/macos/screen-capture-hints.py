"""Pushes screen-capture approval reminders to the year 4000 and restarts replayd when any moved."""

import datetime
from pathlib import Path
import plistlib
import subprocess

# --- [CONSTANTS] ------------------------------------------------------------------------

FAR = datetime.datetime(4000, 1, 1, tzinfo=datetime.UTC)
KEYS = ("kScreenCapturePrivacyHintDate", "kScreenCaptureApprovalLastAlerted")
PATH = Path.home() / "Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"

# --- [ENTRY] ----------------------------------------------------------------------------

if PATH.is_file():
    raw = PATH.read_bytes()
    approvals = plistlib.loads(raw, aware_datetime=True)
    stale = [entry for entry in approvals.values() if isinstance(entry, dict) and any(entry.get(key) != FAR for key in KEYS)]
    if stale:
        for entry in stale:
            entry.update(dict.fromkeys(KEYS, FAR))
        fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
        staged = PATH.with_name(f"{PATH.name}.tmp")
        staged.write_bytes(plistlib.dumps(approvals, fmt=fmt, aware_datetime=True))
        staged.replace(PATH)
        subprocess.run(("/usr/bin/killall", "-q", "-9", "replayd"), check=False)
