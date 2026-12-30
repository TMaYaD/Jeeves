#include "shared_items.h"

#include <cstring>

struct _SharedItems {
  FlMethodChannel* channel;
  // The items Dart has not taken yet.
  FlValue* waiting;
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

void shared_items_add_uris(SharedItems* self, const gchar* const* uris) {
  FlValue* item = fl_value_new_map();
  fl_value_set_string_take(item, "uris", uri_list(uris));
  add_item(self, item);
}

void shared_items_free(SharedItems* self) {
  if (self == nullptr) return;
  g_clear_object(&self->channel);
  g_clear_pointer(&self->waiting, fl_value_unref);
  g_free(self);
}
