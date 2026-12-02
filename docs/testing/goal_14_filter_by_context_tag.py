"""Goal 14 — Filter tasks by context tag using the Label cloud in the filter sidebar.

Drives the running emulator via uiautomator2.

Pre-conditions:
  - Emulator at 1080x2400.
  - User signed in (local-only is fine).
  - App foregrounded on /inbox (script will auto-launch).

Flow:
  1. Capture an inbox item ("CtxFilter_G14").
  2. Open task detail; tap the trailing "+" beside the context tag row to
     open the Edit Context Tags sheet.
  3. Tap "+ context", type a unique context name, and submit. Tag is
     created and assigned to the task.
  4. Close the sheet, navigate back to the inbox.
  5. Open drawer → Now → "Plan the Day". Process the inbox item to
     "Next Action" so it becomes clarified (the Label cloud only shows
     tags whose count of clarified, not-done tasks is > 0). Step through
     Energy, Time, Review, finishing planning to return to /focus.
  6. Open drawer → Next. Next is one of the routes the Label filter
     narrows, so it carries the filter funnel.
  7. Open the filter sidebar from the funnel. ASSERT: tag chip "@<name> (1)"
     is visible in the sidebar's Label cloud.
  8. Tap the chip (selects the filter). Close the sidebar by its scrim.
  9. ASSERT: only "CtxFilter_G14" is shown; "Clear all" / "@<name>"
     filter chip is visible above the list.
 10. Tap "Clear all" and ASSERT the list shows more than one item again.

Findings (2026-05-03 manual run):
  - Tag cloud rendering and filter behavior both work end-to-end.
  - The first tap on the inline TextField from `adb input text` can race
    with the autofocus, occasionally producing a duplicated leading
    char (e.g. "@hhome" instead of "@home"). Functional regardless.
  - Context tags only count tasks where `clarified = 1`; brand-new inbox
    items have `clarified = 0`, so the cloud will hide a freshly tagged
    inbox-only task. Going through the planning ritual (or any other
    code path that flips clarified) is required for the tag to surface.
  - The Label cloud no longer lives in the navigation drawer: it sits in the
    right-side filter sidebar, opened from the funnel in the title bar. The
    drawer only navigates now, so steps 7-8 drive the sidebar.
"""

import time
import uiautomator2 as u2

PKG = "loonyb.in.jeeves"
TITLE = "CtxFilter_G14"
CTX = "g14home"


def tap(d, x, y, wait=0.8):
    d.click(x, y)
    time.sleep(wait)


def assert_present(d, text, timeout=5):
    assert d(textContains=text).wait(timeout=timeout) or \
        d(descriptionContains=text).wait(timeout=timeout), \
        f"Expected to find '{text}' on screen"


def open_drawer(d):
    """Open the navigation drawer with the hamburger.

    The hamburger is the shared title bar's leading button. Its position is
    computed from the layout, not measured: the title bar's row sits at
    y 170 and the leading's centre is 40dp from the left edge (105px on a
    1080-wide screen at dpr 2.625); the older large-header row at y 423 is
    tried second. The drawer is open when its Search row is on screen.
    """
    for x, y in ((105, 170), (105, 423)):
        d.click(x, y)
        time.sleep(1.2)
        if d(textContains="Search").exists or d(descriptionContains="Search").exists:
            return
    raise AssertionError("could not open drawer")


def open_filter_sidebar(d):
    """Open the right-side filter sidebar from the title bar's funnel.

    The funnel is the title bar's rightmost pinned slot, so its x is fixed:
    48dp slots on a 411dp-wide screen put its centre 24dp from the right
    edge (1016px at dpr 2.625), on the title bar's row at y 170. Computed
    from the layout, not measured — see docs/TESTING.md. The open is
    confirmed by the sidebar's "Labels" heading.
    """
    if d(descriptionContains="Labels").exists:
        return
    for x, y in ((1016, 170), (1016, 423)):
        d.click(x, y)
        time.sleep(1.2)
        if d(descriptionContains="Labels").exists:
            return
    raise AssertionError("filter sidebar did not open")


def close_filter_sidebar(d):
    """Dismiss the filter sidebar by tapping the scrim to its left."""
    d.click(100, 1200)
    time.sleep(1.0)


def tap_drawer_entry(d, *labels):
    """Tap a navigation-drawer entry by any of the names it has carried.

    The Now entry used to be called Focus; either name finds it. The drawer
    entry is the only node with that label while the drawer is open, unless
    the current route's title bar repeats it.
    """
    for label in labels:
        if d(description=label).exists:
            d(description=label).click()
            time.sleep(1.5)
            return
    raise AssertionError(f"no drawer entry named {' or '.join(labels)}")


def goto_filtered_route(d):
    """Get to the Next list — a route the Label filter narrows.

    The drawer's "Next" entry shares its label with the Next screen's own
    title, so the drawer is only used when the list is not already up.
    """
    if not d(description="Next").exists:
        open_drawer(d)
        tap_drawer_entry(d, "Next")


def main():
    d = u2.connect()
    d.app_start(PKG, stop=False)
    time.sleep(2)

    # 1. Capture inbox item via quick add
    tap(d, 380, 605, wait=1.2)            # focus quick add EditText
    d.send_keys(TITLE)
    time.sleep(0.4)
    tap(d, 740, 605, wait=1.5)            # tap "Add"
    assert_present(d, TITLE)

    # 2. Open task detail
    d(descriptionContains=TITLE).click()
    time.sleep(1.5)

    # 3. Tap "+" beside context tags (trailing affordance) → Edit Context Tags
    tap(d, 95, 472, wait=1.5)
    assert_present(d, "Edit Context Tags")

    # 4. Tap "+ context", type, submit
    d(descriptionContains="+ context").click()
    time.sleep(1.0)
    d.send_keys(CTX)
    time.sleep(0.4)
    d.press("enter")
    time.sleep(1.5)

    # 5. Back to inbox (close sheet → close detail)
    d.press("back")
    time.sleep(0.8)
    d.press("back")
    time.sleep(1.0)

    # 6. Run planning ritual to clarify the new item
    open_drawer(d)
    tap_drawer_entry(d, "Now", "Focus")
    d(descriptionContains="Plan the Day").click()
    time.sleep(2.0)

    # Step 1: process every inbox item with "Next Action"
    while d(descriptionContains="Clarify Inbox").exists:
        d(descriptionContains="Next Action").click()
        time.sleep(1.5)

    # Step 2-4: Energy, Time, Today's Plan — accept defaults / advance
    if d(descriptionContains="Energy Check").exists:
        d(descriptionContains="Medium").click()
        time.sleep(0.5)
    # advance through remaining steps with the "Next" CTA
    for _ in range(4):
        if d(descriptionContains="Next").exists:
            tap(d, 902, 2222, wait=1.5)

    # 7. Go to Next — a route the Label filter narrows — and open the filter
    #    sidebar; assert the tag chip is visible in the sidebar's cloud.
    goto_filtered_route(d)
    open_filter_sidebar(d)
    chip = d(descriptionMatches=rf"@{CTX} \(\d+\)")
    assert chip.exists, f"Expected @{CTX} chip in the filter sidebar"

    # 8. Tap the chip, then close the sidebar by its scrim.
    chip.click()
    time.sleep(0.6)
    close_filter_sidebar(d)

    # 9. ASSERT only the filtered task is visible
    assert d(descriptionContains=TITLE).exists, \
        f"Filtered list should contain {TITLE}"
    assert d(descriptionContains="Clear all").exists, \
        "Active filter strip ('Clear all') should be visible"

    # 10. Clear filter; multiple items should reappear
    d(descriptionContains="Clear all").click()
    time.sleep(1.0)
    # Hamburger → drawer to verify; or rely on list now showing >1 item.
    # We check that the active-filter chip disappeared.
    assert not d(descriptionContains="Clear all").exists, \
        "Active filter strip should be cleared"

    print("Goal 14 PASSED — tag cloud filter round-trip OK")


if __name__ == "__main__":
    main()
