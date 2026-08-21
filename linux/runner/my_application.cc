#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#include <libsecret/secret.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;

  // A plugin's own credentials. Held on the application object rather than
  // left as a local in my_application_activate() for the same reason
  // windows/runner/flutter_window.h holds its method channels as members: a
  // FlMethodChannel stops answering once nothing is left holding it, and
  // nothing else here retains one for the application's lifetime.
  FlMethodChannel* secrets_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Where the desktop keeps a plugin's own credentials, GNOME/KDE half.
//
// Android has SecretsBridge.kt for this; Windows has secrets_bridge.cpp,
// backed by DPAPI. This is the same channel name and the same three methods
// (read/write/delete, arg "key"/"value"), backed by libsecret's Secret
// Service API -- the standard way a Linux desktop app asks the session
// keyring (GNOME Keyring, KWallet's Secret Service shim, etc.) to hold
// something, rather than a bespoke encryption scheme this app would have to
// maintain the key management for itself.
//
// Deliberately thinner than the Windows and Android bridges: there is no
// local plaintext fallback file here. A Secret Service call fails outright
// -- there is no keyring daemon on a real, if uncommon, minimal-WM or
// headless Linux session -- and that failure is returned to Dart as a
// method-call error rather than swallowed and quietly re-served from disk.
// lib/core/services/plugin_secret_store.dart already has to carry exactly
// that fallback for the same failure mode on iOS, so duplicating it here in
// C would be a second copy of logic that only needs to exist once. Native
// code reporting its failure honestly, and Dart-side code deciding what to
// do about it, is the simpler design as long as it works -- and a failed
// libsecret call is indistinguishable, from Dart's side, from any other
// reason this channel might not answer.
//
// Requires libsecret-1-dev at build time (see linux/CMakeLists.txt) and a
// running Secret Service provider at run time to ever return success.
namespace {

const SecretSchema* SecretsSchema() {
  static const SecretSchema schema = {
      "dev.seanmusic.music_sync.PluginSecret", SECRET_SCHEMA_NONE,
      {
          {"key", SECRET_SCHEMA_ATTRIBUTE_STRING},
          {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING},
      }};
  return &schema;
}

// Every stored item carries this as its Secret Service label -- the string
// a user sees if they ever open Seahorse/KWalletManager and look. It is not
// secret and carries no per-key information.
const char kSecretLabel[] = "Swayve plugin secret";

void SecretsMethodCallCb(FlMethodChannel* channel, FlMethodCall* method_call,
                          gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  FlValue* key_value =
      (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP)
          ? fl_value_lookup_string(args, "key")
          : nullptr;
  if (key_value == nullptr ||
      fl_value_get_type(key_value) != FL_VALUE_TYPE_STRING) {
    g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(
        fl_method_error_response_new("bad_arguments", "every call needs a key",
                                      nullptr));
    fl_method_call_respond(method_call, response, nullptr);
    return;
  }
  const gchar* key = fl_value_get_string(key_value);

  g_autoptr(GError) error = nullptr;
  g_autoptr(FlMethodResponse) response = nullptr;

  if (g_strcmp0(method, "read") == 0) {
    gchar* value = secret_password_lookup_sync(SecretsSchema(), nullptr,
                                                &error, "key", key, nullptr);
    if (error != nullptr) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "keyring_failed", error->message, nullptr));
    } else {
      g_autoptr(FlValue) result =
          value != nullptr ? fl_value_new_string(value) : fl_value_new_null();
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
    }
    // secret_password_free(), not g_free(): it overwrites the plaintext
    // before releasing it, which is the point of asking libsecret for the
    // password in the first place.
    if (value != nullptr) secret_password_free(value);
  } else if (g_strcmp0(method, "write") == 0) {
    FlValue* value_arg =
        args != nullptr ? fl_value_lookup_string(args, "value") : nullptr;
    const gchar* value = (value_arg != nullptr &&
                          fl_value_get_type(value_arg) == FL_VALUE_TYPE_STRING)
                             ? fl_value_get_string(value_arg)
                             : "";
    const gboolean ok =
        secret_password_store_sync(SecretsSchema(), SECRET_COLLECTION_DEFAULT,
                                    kSecretLabel, value, nullptr, &error,
                                    "key", key, nullptr);
    if (!ok) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "keyring_failed",
          error != nullptr ? error->message : "the keyring refused the write",
          nullptr));
    } else {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else if (g_strcmp0(method, "delete") == 0) {
    // Returns FALSE both when nothing matched and when the call itself
    // failed; only |error| tells them apart, and "nothing to delete" is not
    // a failure -- SecretsBridge.kt's own delete is unconditional the same
    // way.
    secret_password_clear_sync(SecretsSchema(), nullptr, &error, "key", key,
                                nullptr);
    if (error != nullptr) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "keyring_failed", error->message, nullptr));
    } else {
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
    }
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  fl_method_call_respond(method_call, response, nullptr);
}

}  // namespace

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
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
    gtk_header_bar_set_title(header_bar, "Swayve");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Swayve");
  }

  // Matches windows/runner/main.cpp exactly: 1360x840 default, with a
  // 640x520 floor below which the transport strip and the always-drawn
  // 60pt top bar stop having anywhere to go — see the comment on
  // kMinimumWidth/kMinimumHeight there for the reasoning. GTK has no
  // per-message DPI callback to hook the way Win32's WM_GETMINMAXINFO
  // needs; a plain size request is the whole story here; GTK/GDK already
  // rescale it per-monitor using the compositor's own integer scale factor.
  gtk_window_set_default_size(window, 1360, 840);
  gtk_widget_set_size_request(GTK_WIDGET(window), 640, 520);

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

  // A plugin's own credentials (session cookies, tokens), Secret-Service-
  // backed. See the SecretsMethodCallCb comment above for why this is wired
  // up by hand here rather than through fl_register_plugins, matching how
  // Windows attaches secrets_bridge.cpp itself rather than through the
  // generated plugin registrant.
  self->secrets_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "dev.seanmusic.music_sync/secrets",
      FL_METHOD_CODEC(fl_standard_method_codec_new()));
  fl_method_channel_set_method_call_handler(
      self->secrets_channel, SecretsMethodCallCb, nullptr, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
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

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Points every window this app creates at the bundled icon, so the taskbar,
// alt-tab switcher and window list show Swayve's mark instead of whatever
// generic fallback the window manager uses for an app with none set.
//
// This matters beyond the packaged installers: a .deb/.rpm/AppImage install
// gets an icon into the system's hicolor theme (see
// tool/linux_package_common.sh), which most window managers pick up via the
// .desktop file's StartupWMClass match — but `flutter run -d linux` and any
// unpackaged execution of the bundle never go through that install step, so
// without this the window has no icon of its own to show, regardless of
// packaging. `/proc/self/exe` resolves to wherever this binary actually sits
// (the bundle root, since CMakeLists.txt installs it there directly), so this
// finds the icon whether the bundle is a dev build, a release build, or one
// that's been copied wholesale into an AppImage or .deb/.rpm's own layout.
static void set_default_window_icon() {
  g_autoptr(GError) error = nullptr;
  g_autofree gchar* exe_path = g_file_read_link("/proc/self/exe", &error);
  if (exe_path == nullptr) {
    g_warning("Could not resolve the running executable's path: %s",
              error->message);
    return;
  }
  g_autofree gchar* bundle_root = g_path_get_dirname(exe_path);
  g_autofree gchar* icon_path =
      g_build_filename(bundle_root, "data", "icon.png", nullptr);

  g_autoptr(GError) icon_error = nullptr;
  if (!gtk_window_set_default_icon_from_file(icon_path, &icon_error)) {
    g_warning("Could not load app icon from %s: %s", icon_path,
              icon_error->message);
  }
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  set_default_window_icon();

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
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
  g_clear_object(&self->secrets_channel);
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

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
