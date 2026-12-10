"""Shell navigation helpers for the emulator goal scripts.

The app's shared title bar (`app/lib/widgets/app_title_bar/app_title_bar.dart`)
puts every shell screen's drawer button, title and page actions in one top
row. Two consequences matter to the scripts:

- The drawer button is the title bar's leading slot, not a button under a
  large title header. The slot's centre is computed from the layout (see
  [DRAWER_BUTTON_XY]); the older position under the large header now lands
  on a list row and opens a task, so no script may tap it.
- The drawer is the shell Scaffold's own drawer, so it is full height and
  covers the title bar rather than sliding in under it. Its navigation rows
  still start well below the title bar, while the title bar's own "Now" title
  sits above them, so the two nodes carrying the same label are told apart by
  position.

Flutter renders a label into the node's content description, so `description=`
is the selector that matches a Flutter label; `text=` never does. A text field
is the exception: its value is not a label but the field's text, so Android
shows it as `text=` (the clarify card's title, for one).
"""

import time

# The Material tooltip on the title bar's leading drawer button
# (MaterialLocalizations.openAppDrawerTooltip). An icon-only button may reach
# the accessibility tree only as a tooltip, so this is tried first and the
# computed coordinate below is the fallback.
DRAWER_BUTTON_LABEL = "Open navigation menu"

# The drawer's own top row, which the scripts use as the "drawer is open"
# marker. Only the drawer carries it.
DRAWER_MARKER_LABEL = "Search"

# Lower edge of the shared title bar's band on the 1080x2400 emulator: the
# status-bar inset plus the 56dp toolbar row ends around y 247. Every node
# the title bar owns lies above that. The drawer's navigation rows lie below
# it too, but the drawer's own Search row sits above it (around y 204), so
# "Search" is not a label this module can tap.
TITLE_BAR_BOTTOM_PX = 300

# Centre of the title bar's leading slot, computed from the layout, not
# measured: the toolbar row's centre sits at y 170 and the leading slot's
# centre is 40dp from the left edge (105px on a 1080-wide screen at dpr
# 2.625). On a pushed screen the same slot holds the back arrow, so one
# click there steps back to the shell and the next opens the drawer.
DRAWER_BUTTON_XY = (105, 170)


def _bounds_top(node):
    """Top edge of an accessibility node, in device pixels."""
    bounds = node.attrib["bounds"]  # "[left,top][right,bottom]"
    return int(bounds.split("][")[0].split(",")[1])


def _nodes_with_label(d, label):
    """Every node whose content description starts with `label`.

    A drawer row is a ListTile, and Flutter merges the tile's title and its
    trailing text into one accessibility node, so a row that shows a count
    reads "Next\\n1" rather than "Next". The label is therefore matched on
    the first line of the description only, so "Next" never picks up
    "Next Action".
    """
    nodes = d.xpath(f'//*[starts-with(@content-desc, "{label}")]').all()
    return [n for n in nodes
            if n.attrib.get("content-desc", "").split("\n")[0].strip() == label]


def drawer_is_open(d):
    """True when the navigation drawer is showing."""
    return d(descriptionContains=DRAWER_MARKER_LABEL).exists


def open_drawer(d, wait=1.2):
    """Open the shell's navigation drawer.

    The drawer button is found by its label where the label reaches the
    accessibility tree, and by the leading slot's computed coordinate
    otherwise. On a pushed screen that slot is the back arrow, so the first
    click steps back to the shell and the next one opens the drawer.
    """
    for _ in range(4):
        button = d(description=DRAWER_BUTTON_LABEL)
        if button.exists:
            button.click()
        else:
            d.click(*DRAWER_BUTTON_XY)
        time.sleep(wait)
        if drawer_is_open(d):
            return
    raise AssertionError(
        "could not open the navigation drawer: neither the "
        f"'{DRAWER_BUTTON_LABEL}' button nor the leading-slot coordinate "
        f"{DRAWER_BUTTON_XY} opened it within {4 * wait:.1f}s"
    )


def tap_drawer_entry(d, *labels, timeout=6.0):
    """Tap a row of the open navigation drawer by its label.

    The drawer repeats some of the title bar's titles ("Now"), so the drawer's
    copy is the one below the title bar. Picking by position keeps the
    selector from ever hitting the title bar's title of the same name. A row
    that shows a count is matched on the label alone, so the count does not
    have to be known.
    """
    deadline = time.time() + timeout
    while time.time() < deadline:
        for label in labels:
            nodes = _nodes_with_label(d, label)
            drawer_nodes = [n for n in nodes
                            if _bounds_top(n) >= TITLE_BAR_BOTTOM_PX]
            if drawer_nodes:
                drawer_nodes[-1].click()
                time.sleep(1.5)
                return
        time.sleep(0.5)
    raise AssertionError(
        f"no drawer row named {' or '.join(labels)} below the title bar "
        f"(y >= {TITLE_BAR_BOTTOM_PX}); is the drawer open?"
    )


def focus_quick_add(d, timeout=6.0):
    """Focus the quick-add field by its hint, never by a coordinate."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        field = d.xpath('//*[@hint="What\'s on your mind?"]')
        if field.exists:
            field.click()
            time.sleep(0.4)
            return
        time.sleep(0.5)
    raise AssertionError(
        "quick-add field not found (hint \"What's on your mind?\")"
    )


def capture_inbox_item(d, title):
    """Type `title` into the quick-add field and submit it."""
    focus_quick_add(d)
    d.send_keys(title)
    time.sleep(0.4)
    d(description="Add").click()
    time.sleep(1.0)
    assert d(descriptionContains=title).exists, f"capture failed for {title}"
