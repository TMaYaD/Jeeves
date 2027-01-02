#include "shared_items.h"

#include <cstring>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

// What a drop is asked for. Which of them it keeps is decided in Dart.
typedef enum { DROP_URIS, DROP_MOZ_URL, DROP_IMAGE, DROP_TEXT } DropKind;

// The drop being read: every format is asked for at once, while the drag
// selection is still its source's.
typedef struct {
  GdkDragContext* context;
  GdkAtom targets[4];
  DropKind kinds[4];
  int count;
  // The answers still to come.
  int unanswered;
  // Whether what has arrived is only part of what was dropped.
  gboolean cut_off;
  FlValue* item;
} Drop;

struct _SharedItems {
  FlMethodChannel* channel;
  // The items Dart has not taken yet.
  FlValue* waiting;
  Drop drop;
};

// Keeps [item], taking ownership of it, and tells Dart. A message nobody hears
// yet is no loss: Dart takes what is here when it starts.
static void add_item(SharedItems* self, FlValue* item) {
  fl_value_append_take(self->waiting, item);
  fl_method_channel_invoke_method(self->channel, "waiting", nullptr, nullptr,
                                  nullptr, nullptr);
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* method_call,
                           gpointer user_data) {
  SharedItems* self = static_cast<SharedItems*>(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(method_call), "take") == 0) {
    g_autoptr(FlValue) taken = self->waiting;
    self->waiting = fl_value_new_list();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(taken));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to answer %s: %s",
              fl_method_call_get_name(method_call), error->message);
  }
}

SharedItems* shared_items_new(FlBinaryMessenger* messenger) {
  SharedItems* self = g_new0(SharedItems, 1);
  self->waiting = fl_value_new_list();
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->channel = fl_method_channel_new(messenger, "jeeves/linux_share",
                                        FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb, self,
                                            nullptr);
  return self;
}

// The strings of [uris] that Dart can be given: it takes UTF-8 only.
static FlValue* uri_list(const gchar* const* uris) {
  FlValue* list = fl_value_new_list();
  for (; *uris != nullptr; uris++) {
    if (g_utf8_validate(*uris, -1, nullptr)) {
      fl_value_append_take(list, fl_value_new_string(*uris));
    }
  }
  return list;
}

// The image formats taken, the first offered one of these.
static const gchar* const image_types[] = {"image/png", "image/jpeg",
                                           "image/webp", "image/gif"};

// How Chrome offers an image under Wayland: this, then the file name.
static const gchar chrome_image_prefix[] = "application/octet-stream;name=";

static void clear_drop(SharedItems* self) {
  g_clear_object(&self->drop.context);
  g_clear_pointer(&self->drop.item, fl_value_unref);
  self->drop.count = 0;
  self->drop.unanswered = 0;
  self->drop.cut_off = FALSE;
}

static void want(SharedItems* self, GdkAtom target, DropKind kind) {
  if (target == GDK_NONE) return;
  self->drop.targets[self->drop.count] = target;
  self->drop.kinds[self->drop.count] = kind;
  self->drop.count++;
}

static GtkTargetList* uri_targets() {
  GtkTargetList* targets = gtk_target_list_new(nullptr, 0);
  gtk_target_list_add_uri_targets(targets, 0);
  return targets;
}

static GtkTargetList* text_targets() {
  GtkTargetList* targets = gtk_target_list_new(nullptr, 0);
  gtk_target_list_add_text_targets(targets, 0);
  return targets;
}

// The one image format to ask for among those offered, or GDK_NONE.
static GdkAtom offered_image(GdkDragContext* context) {
  GList* offered = gdk_drag_context_list_targets(context);
  for (const gchar* type : image_types) {
    GdkAtom atom = gdk_atom_intern_static_string(type);
    if (g_list_find(offered, GDK_ATOM_TO_POINTER(atom)) != nullptr) {
      return atom;
    }
  }
  for (GList* entry = offered; entry != nullptr; entry = entry->next) {
    GdkAtom atom = GDK_POINTER_TO_ATOM(entry->data);
    g_autofree gchar* name = gdk_atom_name(atom);
    if (g_str_has_prefix(name, chrome_image_prefix)) return atom;
  }
  return GDK_NONE;
}

// Whether an answer of [length] means the drag was lost while it was read.
// Wayland gives a negative length only then: a newer drag took its place, or the
// source fell silent. A format the source cannot supply comes back empty there.
// X11 answers that one with a negative length too, so nothing is known from it.
static gboolean lost_while_read(GtkWidget* widget, gint length) {
#ifdef GDK_WINDOWING_WAYLAND
  return length < 0 &&
         GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(widget));
#else
  return FALSE;
#endif
}

// Ends the drop, every format having been answered.
static void finish_drop(SharedItems* self, guint time) {
  Drop* drop = &self->drop;
  // Part of a drop is not taken as the whole: an empty item makes Dart say it
  // was not added. The drag is not finished, as Wayland has one context for
  // every drag and finishing it would end the newer one.
  if (drop->cut_off) {
    add_item(self, fl_value_new_map());
    clear_drop(self);
    return;
  }
  gboolean received = fl_value_get_length(drop->item) > 0;
  // Never asks the source to delete what it gave.
  gtk_drag_finish(drop->context, received, FALSE, time);
  if (received) add_item(self, fl_value_ref(drop->item));
  clear_drop(self);
}

// The action to take a drag with, or none. Never MOVE, or the other app would
// delete its original.
static GdkDragAction drop_action(GdkDragContext* context) {
  GdkDragAction suggested = gdk_drag_context_get_suggested_action(context);
  if (suggested == GDK_ACTION_COPY || suggested == GDK_ACTION_LINK) {
    return suggested;
  }
  GdkDragAction offered = gdk_drag_context_get_actions(context);
  if (offered & GDK_ACTION_COPY) return GDK_ACTION_COPY;
  if (offered & GDK_ACTION_LINK) return GDK_ACTION_LINK;
  return static_cast<GdkDragAction>(0);
}

// Answers for the drag in place of GTK's default, which matches a fixed list of
// targets only, and Chrome's has the file name in it.
static gboolean drag_motion_cb(GtkWidget* widget, GdkDragContext* context,
                               gint x, gint y, guint time, gpointer user_data) {
  GdkDragAction action = drop_action(context);
  if (action == 0 ||
      (gtk_drag_dest_find_target(widget, context, nullptr) == GDK_NONE &&
       offered_image(context) == GDK_NONE)) {
    return FALSE;
  }
  gdk_drag_status(context, action, time);
  return TRUE;
}

// GTK passes on the answer for a listed target only, so one that is known from
// the offer alone is listed before it is asked for. It stays listed.
static void list_target(GtkWidget* widget, GdkAtom target) {
  GtkTargetList* targets = gtk_drag_dest_get_target_list(widget);
  if (!gtk_target_list_find(targets, target, nullptr)) {
    gtk_target_list_add(targets, target, 0, 0);
  }
}

static gboolean drag_drop_cb(GtkWidget* widget, GdkDragContext* context, gint x,
                             gint y, guint time, gpointer user_data) {
  SharedItems* self = static_cast<SharedItems*>(user_data);
  // One drop is read at a time, and another is refused so that its source hears
  // back. GTK gives up on a silent source, so a drop cannot stay here for good.
  if (self->drop.context != nullptr) {
    gtk_drag_finish(context, FALSE, FALSE, time);
    return TRUE;
  }
  self->drop.context = GDK_DRAG_CONTEXT(g_object_ref(context));
  self->drop.item = fl_value_new_map();

  GtkTargetList* uris = uri_targets();
  want(self, gtk_drag_dest_find_target(widget, context, uris), DROP_URIS);
  gtk_target_list_unref(uris);
  GdkAtom moz_url = gdk_atom_intern_static_string("text/x-moz-url");
  if (g_list_find(gdk_drag_context_list_targets(context),
                  GDK_ATOM_TO_POINTER(moz_url)) != nullptr) {
    want(self, moz_url, DROP_MOZ_URL);
  }
  GdkAtom image = offered_image(context);
  if (image != GDK_NONE) list_target(widget, image);
  want(self, image, DROP_IMAGE);
  GtkTargetList* text = text_targets();
  want(self, gtk_drag_dest_find_target(widget, context, text), DROP_TEXT);
  gtk_target_list_unref(text);

  Drop* drop = &self->drop;
  drop->unanswered = drop->count;
  if (drop->count == 0) finish_drop(self, time);
  // Counted first, as the last answer ends the drop.
  const int count = drop->count;
  for (int i = 0; i < count; i++) {
    gtk_drag_get_data(widget, context, drop->targets[i], time);
  }
  return TRUE;
}

static void drag_data_received_cb(GtkWidget* widget, GdkDragContext* context,
                                  gint x, gint y, GtkSelectionData* data,
                                  guint info, guint time, gpointer user_data) {
  SharedItems* self = static_cast<SharedItems*>(user_data);
  Drop* drop = &self->drop;
  if (context != drop->context) return;
  GdkAtom target = gtk_selection_data_get_target(data);
  int answered = 0;
  while (answered < drop->count && drop->targets[answered] != target) {
    answered++;
  }
  if (answered == drop->count) return;
  // Each format is answered once.
  drop->targets[answered] = GDK_NONE;
  DropKind kind = drop->kinds[answered];

  // Negative when there is no answer.
  gint length = gtk_selection_data_get_length(data);
  if (lost_while_read(widget, length)) drop->cut_off = TRUE;
  switch (kind) {
    case DROP_URIS: {
      g_auto(GStrv) uris = gtk_selection_data_get_uris(data);
      if (uris != nullptr && uris[0] != nullptr) {
        fl_value_set_string_take(drop->item, "uris", uri_list(uris));
      }
      break;
    }
    case DROP_TEXT: {
      g_autofree guchar* text = gtk_selection_data_get_text(data);
      const gchar* value = reinterpret_cast<const gchar*>(text);
      if (value != nullptr && g_utf8_validate(value, -1, nullptr)) {
        fl_value_set_string_take(drop->item, "text",
                                 fl_value_new_string(value));
      }
      break;
    }
    case DROP_MOZ_URL:
    case DROP_IMAGE:
      if (length > 0) {
        fl_value_set_string_take(
            drop->item, kind == DROP_IMAGE ? "image" : "mozUrl",
            fl_value_new_uint8_list(gtk_selection_data_get_data(data), length));
      }
      break;
  }
  if (--drop->unanswered == 0) finish_drop(self, time);
}

void shared_items_accept_drops(SharedItems* self, GtkWidget* widget) {
  // No defaults: drag_motion_cb answers the drag and drag_drop_cb asks for
  // what is dropped. Never MOVE, as in drop_action.
  gtk_drag_dest_set(
      widget, static_cast<GtkDestDefaults>(0), nullptr, 0,
      static_cast<GdkDragAction>(GDK_ACTION_COPY | GDK_ACTION_LINK));
  GtkTargetList* targets = uri_targets();
  gtk_target_list_add(targets, gdk_atom_intern_static_string("text/x-moz-url"),
                      0, 0);
  for (const gchar* type : image_types) {
    gtk_target_list_add(targets, gdk_atom_intern_static_string(type), 0, 0);
  }
  gtk_target_list_add_text_targets(targets, 0);
  gtk_drag_dest_set_target_list(widget, targets);
  gtk_target_list_unref(targets);

  g_signal_connect(widget, "drag-motion", G_CALLBACK(drag_motion_cb), self);
  g_signal_connect(widget, "drag-drop", G_CALLBACK(drag_drop_cb), self);
  g_signal_connect(widget, "drag-data-received",
                   G_CALLBACK(drag_data_received_cb), self);
}

void shared_items_add_uris(SharedItems* self, const gchar* const* uris) {
  FlValue* item = fl_value_new_map();
  fl_value_set_string_take(item, "uris", uri_list(uris));
  add_item(self, item);
}

void shared_items_free(SharedItems* self) {
  if (self == nullptr) return;
  clear_drop(self);
  g_clear_object(&self->channel);
  g_clear_pointer(&self->waiting, fl_value_unref);
  g_free(self);
}
