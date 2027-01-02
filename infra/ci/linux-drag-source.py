#!/usr/bin/env python3
"""A window to drag from, for linux-share-check.sh (#1500).

Usage: linux-drag-source.py [--title <title>] [--release <file>]
           <marker-prefix> <target> <file> [<target> <file>...]

It offers each target with the bytes of its file. It also offers to move them,
and writes <marker-prefix>.deleted if it is ever asked to delete what it gave.
When asked for its data it writes <marker-prefix>.asked, and with --release it
does not answer until <file> exists. When the drag is over it writes
<marker-prefix>.ended, holding "taken", "refused" (dropped, and the other app
said it failed) or "cancelled" (never dropped).

It needs the system Python with python3-gi and gir1.2-gtk-3.0.
"""
import argparse
import pathlib
import time

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, Gtk  # noqa: E402


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--title", default="Drag source")
    parser.add_argument("--release", type=pathlib.Path)
    parser.add_argument("marker_prefix")
    parser.add_argument("pairs", nargs="+")
    arguments = parser.parse_args()
    pairs = arguments.pairs
    offers = [
        (target, pathlib.Path(path).read_bytes())
        for target, path in zip(pairs[::2], pairs[1::2])
    ]

    def marker(name):
        return pathlib.Path(f"{arguments.marker_prefix}.{name}")

    def give(widget, context, selection, info, timestamp):
        marker("asked").touch()
        while arguments.release and not arguments.release.exists():
            time.sleep(0.1)
        selection.set(selection.get_target(), 8, offers[info][1])

    cancelled = []

    def cancel(widget, context, result):
        cancelled.append(result)
        return False

    # GTK tells a source that every finished drop succeeded: only GDK holds
    # what the other app answered.
    def end(widget, context):
        outcome = "taken" if Gdk.drag_drop_succeeded(context) else "refused"
        marker("ended").write_text("cancelled" if cancelled else outcome)

    source = Gtk.EventBox()
    source.add(Gtk.Label(label="Drag from here"))
    source.drag_source_set(
        Gdk.ModifierType.BUTTON1_MASK,
        [Gtk.TargetEntry.new(target, 0, i) for i, (target, _) in enumerate(offers)],
        Gdk.DragAction.COPY | Gdk.DragAction.MOVE | Gdk.DragAction.LINK,
    )
    source.connect("drag-data-get", give)
    source.connect("drag-failed", cancel)
    source.connect("drag-end", end)
    source.connect(
        "drag-data-delete",
        lambda widget, context: marker("deleted").touch(),
    )

    window = Gtk.Window(title=arguments.title)
    window.set_default_size(300, 300)
    window.add(source)
    window.connect("destroy", Gtk.main_quit)
    window.show_all()
    Gtk.main()


if __name__ == "__main__":
    main()
