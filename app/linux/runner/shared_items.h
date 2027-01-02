#ifndef FLUTTER_SHARED_ITEMS_H_
#define FLUTTER_SHARED_ITEMS_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// What other apps sent to Jeeves, held until Dart takes it (#1500).
//
// An item is a map with any of "uris" (list of strings), "mozUrl" (bytes),
// "image" (bytes) and "text" (string). The rules for what becomes of one are
// in app/lib/capture/linux_shared_items.dart; nothing is decided here.
//
// Dart calls "take" on jeeves/linux_share, which answers with the list and
// empties it; "waiting" tells Dart that something was added. Nothing that was
// sent is ever logged.
typedef struct _SharedItems SharedItems;

SharedItems* shared_items_new(FlBinaryMessenger* messenger);

// Makes [widget] a place to drop text, links, images and files. A drop is
// only ever a copy: the app it came from keeps its own.
void shared_items_accept_drops(SharedItems* self, GtkWidget* widget);

// Adds one item holding these addresses.
void shared_items_add_uris(SharedItems* self, const gchar* const* uris);

void shared_items_free(SharedItems* self);

#endif  // FLUTTER_SHARED_ITEMS_H_
