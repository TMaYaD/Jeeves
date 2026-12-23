"""Goal 13 — Someday/Maybe round trip.

Drives the running emulator via uiautomator2.

Pre-conditions:
  - Emulator at 1080x2400.
  - User signed in (local-only is fine).
  - App foregrounded on /inbox (or any shell route — script auto-navigates).

Flow:
  1. Capture an inbox item ("RoundtripTask_G13").
  2. Open drawer → Now → "Plan the Day" (Daily Planning ritual).
  3. In step 1 "Clarify Inbox", scroll to the PROCESS TO section and tap
     "Maybe". Item moves out of inbox; ritual advances to next step.
  4. Back out of planning. Open drawer → "Someday/Maybe" inventory.
  5. ASSERT: "RoundtripTask_G13" is visible in the Someday/Maybe list.
  6. Tap the task to open task detail. Tap the status pill.
  7. In the status sheet, tap "Next Action" (or whichever affordance
     restores the intent to next).  This is the resurrection step.
  8. Open drawer → Next.
  9. ASSERT: "RoundtripTask_G13" is visible in Next.

The drawer is opened through the shared title bar's leading slot and its
rows are picked by label below the title bar, so the script never taps a
list row on the way — see docs/testing/shell_nav.py.

Note (2026-05-03 manual run): The status sheet for a Maybe item only
exposes "Waiting For ›", "Done", and "Trash" — there is no direct
"Next Action" / restore tile (see widgets/task_status_row.dart). The
resurrection affordance is missing. This script asserts the desired
behaviour and will fail until the affordance lands; treat the failure
in step 7/9 as the bug signal.
"""

import os
import sys
import time

import uiautomator2 as u2

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from shell_nav import (  # noqa: E402
    capture_inbox_item,
    open_drawer,
    tap_drawer_entry,
)

PKG = "loonyb.in.jeeves"
TITLE = "RoundtripTask_G13"


def main():
    d = u2.connect()
    d.app_stop(PKG)
    d.app_start(PKG)
    time.sleep(4)

    # 1. Capture inbox item
    capture_inbox_item(d, TITLE)

    # 2. Open drawer → Now → Plan the Day
    open_drawer(d)
    tap_drawer_entry(d, "Now")
    time.sleep(1.5)
    d(description="Plan the Day").click()
    time.sleep(2)

    # 3. Clarify Inbox → Maybe
    assert d(description="Clarify Inbox").exists, "not on Clarify Inbox step"
    d.swipe(540, 1800, 540, 800)  # reveal Maybe button below the fold
    time.sleep(0.5)
    d(description="Maybe").click()
    time.sleep(1.5)

    # 4. Exit planning ritual back to shell. Use system back; if app dies,
    #    cold-relaunch (planning state is in-memory).
    d.press("back")
    time.sleep(1)
    if not d(description="Inbox").exists:
        d.app_start(PKG)
        time.sleep(4)

    # 5. Drawer → Maybe → assert visible
    open_drawer(d)
    tap_drawer_entry(d, "Someday/Maybe")
    time.sleep(1.5)
    assert d(descriptionContains=TITLE).exists, \
        f"task '{TITLE}' missing from Someday/Maybe list"

    # 6. Open task detail; tap status pill
    d(descriptionContains=TITLE).click()
    time.sleep(1)
    d(description="Someday").click()  # status pill label for Maybe items
    time.sleep(0.8)

    # 7. Resurrect: tap Next Action (currently missing — see top-of-file note)
    assert d(description="Next Action").exists, \
        "RESURRECTION AFFORDANCE MISSING: status sheet for Maybe item " \
        "exposes Waiting For/Done/Trash but no Next Action/Restore tile"
    d(description="Next Action").click()
    time.sleep(1)

    # 8. Drawer → Next
    d.press("back")
    time.sleep(0.5)
    open_drawer(d)
    tap_drawer_entry(d, "Next")
    time.sleep(1.5)

    # 9. Assert visible in Next
    assert d(descriptionContains=TITLE).exists, \
        f"task '{TITLE}' missing from Next after resurrection"

    print("Goal 13 OK: round-tripped via Someday/Maybe.")


if __name__ == "__main__":
    main()
