#!/usr/bin/env python3
"""A window to drag from, for linux-share-check.sh (#1500).

Usage: linux-drag-source.py <deleted-marker> <target> <file> [<target> <file>...]

It offers each target with the bytes of its file. It also offers to move them,
and writes <deleted-marker> if it is ever asked to delete what it gave.

It needs the system Python with python3-gi and gir1.2-gtk-3.0.
"""
import pathlib
import sys

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, Gtk  # noqa: E402


def main():
    marker, *pairs = sys.argv[1:]
    offers = [
        (target, pathlib.Path(path).read_bytes())
        for target, path in zip(pairs[::2], pairs[1::2])
    ]

    source = Gtk.EventBox()
    source.add(Gtk.Label(label="Drag from here"))
    source.drag_source_set(
        Gdk.ModifierType.BUTTON1_MASK,
        [Gtk.TargetEntry.new(target, 0, i) for i, (target, _) in enumerate(offers)],
        Gdk.DragAction.COPY | Gdk.DragAction.MOVE | Gdk.DragAction.LINK,
    )
    source.connect(
        "drag-data-get",
        lambda widget, context, selection, info, time: selection.set(
            selection.get_target(), 8, offers[info][1]
        ),
    )
    source.connect(
        "drag-data-delete",
        lambda widget, context: pathlib.Path(marker).touch(),
    )

    window = Gtk.Window(title="Drag source")
    window.set_default_size(300, 300)
    window.add(source)
    window.connect("destroy", Gtk.main_quit)
    window.show_all()
    Gtk.main()


if __name__ == "__main__":
    main()
