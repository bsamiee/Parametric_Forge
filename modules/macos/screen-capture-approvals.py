"""Moves replayd screen capture alert dates to year 4000 and restarts replayd when a date changed."""

import datetime
from pathlib import Path
import plistlib
lazy import subprocess

# --- [CONSTANTS] ------------------------------------------------------------------------

APPROVALS = Path.home() / "Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
ALERT_DATES = frozendict.fromkeys(
    ("kScreenCapturePrivacyHintDate", "kScreenCaptureApprovalLastAlerted"), datetime.datetime(4000, 1, 1, tzinfo=datetime.UTC)
)

# --- [COMPOSITION] ----------------------------------------------------------------------

if APPROVALS.is_file():
    raw = APPROVALS.read_bytes()
    approvals = plistlib.loads(raw, aware_datetime=True)
    deferred = {app: approval | ALERT_DATES if isinstance(approval, dict) else approval for app, approval in approvals.items()}
    if deferred != approvals:
        fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
        staged = APPROVALS.with_suffix(".tmp")
        staged.write_bytes(plistlib.dumps(deferred, fmt=fmt, aware_datetime=True))
        staged.replace(APPROVALS)
        subprocess.run(("/usr/bin/killall", "-q", "-9", "replayd"), check=False)
