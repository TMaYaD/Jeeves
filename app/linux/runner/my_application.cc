#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include <cstring>

#include "flutter/generated_plugin_registrant.h"
#include "shared_items.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* shell_channel;
  SharedItems* shared_items;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Brings the window forward after a click on one of its notifications (#1467).
// [token] is what the desktop gave with the click, or null.
static void bring_to_front(GtkWindow* window, const gchar* token) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
#ifdef GDK_WINDOWING_WAYLAND
  // Wayland lets a window come forward only with the desktop's token.
  if (GDK_IS_WAYLAND_DISPLAY(display) && token != nullptr) {
    gdk_wayland_display_set_startup_notification_id(display, token);
    gtk_window_present(window);
    return;
  }
#endif
#ifdef GDK_WINDOWING_X11
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  if (GDK_IS_X11_DISPLAY(display) && gdk_window != nullptr) {
    // X11 desktops refuse without the current time, and asking the server for
    // it never returns unless the window hears property changes.
    gdk_window_set_events(
        gdk_window, static_cast<GdkEventMask>(gdk_window_get_events(gdk_window) |
                                              GDK_PROPERTY_CHANGE_MASK));
    gtk_window_present_with_time(window, gdk_x11_get_server_time(gdk_window));
    return;
  }
#endif
  gtk_window_present(window);
}

static void shell_method_call_cb(FlMethodChannel* channel,
                                 FlMethodCall* method_call,
                                 gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(method_call), "bringToFront") == 0) {
    FlValue* token = fl_method_call_get_args(method_call);
    bring_to_front(
        GTK_WINDOW(user_data),
        token != nullptr && fl_value_get_type(token) == FL_VALUE_TYPE_STRING
            ? fl_value_get_string(token)
            : nullptr);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to answer %s: %s",
              fl_method_call_get_name(method_call), error->message);
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  // One copy of Jeeves at a time, because two would write the same local
  // stores. Opening it again brings the open window forward.
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows != nullptr) {
    gtk_window_present(GTK_WINDOW(windows->data));
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Jeeves");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  }
  // Also with a header bar: the window switcher and `wmctrl` read this title.
  gtk_window_set_title(window, "Jeeves");

  gtk_window_set_default_size(window, 800, 600);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->shell_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "jeeves/linux_shell", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->shell_channel, shell_method_call_cb, window, nullptr);

  self->shared_items = shared_items_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)));
  shared_items_accept_drops(self->shared_items, GTK_WIDGET(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Takes the addresses a launch of Jeeves was given, this one's or a later
// one's: a later launch sends them over D-Bus to the copy that is open.
static void share_activate_cb(GSimpleAction* action, GVariant* parameter,
                              gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  // Creates the window, or brings it forward.
  g_application_activate(G_APPLICATION(self));
  g_autofree const gchar** uris = g_variant_get_strv(parameter, nullptr);
  shared_items_add_uris(self->shared_items, uris);
}

// What the command line asks Jeeves to take in, as addresses. A path is made
// one here, because a relative path means this process's folder.
static GPtrArray* addresses_from(const gchar* const* arguments) {
  GPtrArray* addresses = g_ptr_array_new_with_free_func(g_free);
  for (; *arguments != nullptr; arguments++) {
    const gchar* argument = *arguments;
    if (argument[0] == '\0' || argument[0] == '-') continue;
    g_autofree gchar* scheme = g_uri_parse_scheme(argument);
    gchar* address = nullptr;
    if (scheme != nullptr) {
      // Kept as it came: GFile may rewrite a link.
      address = g_strdup(argument);
    } else {
      g_autoptr(GFile) file = g_file_new_for_commandline_arg(argument);
      address = g_file_get_uri(file);
    }
    // D-Bus carries UTF-8 only.
    if (g_utf8_validate(address, -1, nullptr)) {
      g_ptr_array_add(addresses, address);
    } else {
      g_free(address);
    }
  }
  return addresses;
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_autoptr(GPtrArray) addresses =
      addresses_from(self->dart_entrypoint_arguments);
  if (addresses->len > 0) {
    g_action_group_activate_action(
        G_ACTION_GROUP(application), "share",
        g_variant_new_strv(
            reinterpret_cast<const gchar* const*>(addresses->pdata),
            addresses->len));
  } else {
    g_application_activate(application);
  }
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);

  g_autoptr(GSimpleAction) share =
      g_simple_action_new("share", G_VARIANT_TYPE_STRING_ARRAY);
  g_signal_connect(share, "activate", G_CALLBACK(share_activate_cb),
                   application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(share));
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->shell_channel);
  g_clear_pointer(&self->shared_items, shared_items_free);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // No "flags": the default is a unique application, so a second launch
  // activates the first one (see my_application_activate).
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     nullptr));
}
