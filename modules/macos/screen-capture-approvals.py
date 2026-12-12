"""Moves replayd screen capture alert dates to year 4000 and restarts replayd when a date changed."""

import datetime
import os
from pathlib import Path
import plistlib
lazy import subprocess
lazy import tempfile

# --- [CONSTANTS] ------------------------------------------------------------------------

APPROVALS = Path.home() / "Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
ALERT_DATES = frozendict.fromkeys(
    ("kScreenCapturePrivacyHintDate", "kScreenCaptureApprovalLastAlerted"), datetime.datetime(4000, 1, 1, tzinfo=datetime.UTC)
)

# --- [COMPOSITION] ----------------------------------------------------------------------


def main() -> None:
    """Defer screen capture alert dates atomically and restart replayd when changed."""
    if not APPROVALS.is_file():
        return
    raw = APPROVALS.read_bytes()
    approvals = plistlib.loads(raw, aware_datetime=True)
    deferred = {app: approval | ALERT_DATES if isinstance(approval, dict) else approval for app, approval in approvals.items()}
    if deferred == approvals:
        return
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    fd, tmp_name = tempfile.mkstemp(dir=APPROVALS.parent, prefix=f".{APPROVALS.name}.")
    os.close(fd)
    staged = Path(tmp_name)
    try:
        staged.write_bytes(plistlib.dumps(deferred, fmt=fmt, aware_datetime=True))
        staged.chmod(APPROVALS.stat().st_mode)
        staged.replace(APPROVALS)
    except BaseException:
        staged.unlink(missing_ok=True)
        raise
    subprocess.run(("/usr/bin/killall", "-q", "-9", "replayd"), check=False)


if __name__ == "__main__":
    main()
