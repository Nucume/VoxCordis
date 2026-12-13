#include "my_application.h"

#include <epoxy/gl.h>
#include <flutter_linux/flutter_linux.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include "flutter/generated_plugin_registrant.h"
#include "main_thread_watch.h"
#include "warm_up.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // The window and its Flutter view: one per process. A second view made in
  // a copy that is closing never works (an outline of a window, or one that
  // doesn't respond).
  gboolean window_made;
  // VoxCordis is quitting (Quit, an update): the app says so over
  // voxcordis/window before it closes anything.
  gboolean quitting;
  // Someone opened VoxCordis while it was quitting: start again afterwards.
  gboolean reopen;
  FlMethodChannel* window_channel;
  // Whether Flutter draws with Impeller (else Skia), for the Speed log.
  gboolean impeller;
};

// Shown to a second launch (over D-Bus, with the app's actions) while this
// copy is quitting, so it waits for this one to go instead of handing over.
static constexpr char kQuittingAction[] = "quitting";

// The argument the login item starts VoxCordis with (Background.startHiddenArg).
static constexpr char kStartHiddenArg[] = "--background";

// How long a new launch waits for a quitting copy to go.
static constexpr gint64 kWaitForQuitUs = 30 * G_USEC_PER_SEC;

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static void mark_quitting(MyApplication* self) {
  if (self->quitting) return;
  self->quitting = TRUE;
  g_autoptr(GSimpleAction) action = g_simple_action_new(kQuittingAction, nullptr);
  g_action_map_add_action(G_ACTION_MAP(self), G_ACTION(action));
}

// What draws the window, for Settings > Logs > Speed: the OpenGL renderer
// GTK gets for this window (the same driver the Flutter view uses, so a
// software renderer such as llvmpipe shows here) and whether the session
// is Wayland or X11. Made once on a context of its own; whatever context
// was current stays current.
static gchar* graphics_description(GtkWidget* widget) {
  GdkWindow* gdk_window = gtk_widget_get_window(widget);
  const char* session = "unknown";
#ifdef GDK_WINDOWING_WAYLAND
  if (GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(widget))) {
    session = "Wayland";
  }
#endif
#ifdef GDK_WINDOWING_X11
  if (GDK_IS_X11_DISPLAY(gtk_widget_get_display(widget))) session = "X11";
#endif
  if (gdk_window == nullptr) return g_strdup_printf("%s session", session);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GdkGLContext) context =
      gdk_window_create_gl_context(gdk_window, &error);
  if (context == nullptr || !gdk_gl_context_realize(context, &error)) {
    return g_strdup_printf("%s session, OpenGL unavailable (%s)", session,
                           error != nullptr ? error->message : "unknown");
  }
  GdkGLContext* previous = gdk_gl_context_get_current();
  if (previous != nullptr) g_object_ref(previous);
  gdk_gl_context_make_current(context);
  const char* renderer = reinterpret_cast<const char*>(glGetString(GL_RENDERER));
  const char* version = reinterpret_cast<const char*>(glGetString(GL_VERSION));
  gchar* text = g_strdup_printf("%s session, %s, OpenGL %s", session,
                                renderer != nullptr ? renderer : "unknown",
                                version != nullptr ? version : "unknown");
  if (previous != nullptr) {
    gdk_gl_context_make_current(previous);
    g_object_unref(previous);
  } else {
    gdk_gl_context_clear_current();
  }
  return text;
}

// voxcordis/window: "quitting", sent by the app as Quit begins; "graphics",
// what draws the window; "warmUp", what coming back to the front last had
// to fetch back into memory (see warm_up.h); "mainThread", where the main
// thread was held up since the last call (see main_thread_watch.h).
static void window_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "quitting") == 0) {
    mark_quitting(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (strcmp(fl_method_call_get_name(call), "graphics") == 0) {
    GtkWindow* window = gtk_application_get_active_window(GTK_APPLICATION(self));
    g_autofree gchar* gl =
        window != nullptr ? graphics_description(GTK_WIDGET(window))
                          : g_strdup("no window");
    g_autofree gchar* text = g_strdup_printf(
        "%s, Flutter on %s", gl, self->impeller ? "Impeller" : "Skia");
    g_autoptr(FlValue) value = fl_value_new_string(text);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  } else if (strcmp(fl_method_call_get_name(call), "mainThread") == 0) {
    g_autoptr(FlValue) value = main_thread_watch_take();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  } else if (strcmp(fl_method_call_get_name(call), "warmUp") == 0) {
    g_autofree gchar* text = warm_up_report();
    g_autoptr(FlValue) value =
        text != nullptr ? fl_value_new_string(text) : fl_value_new_null();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// The window came to the front: fetch back what memory pressure moved out
// while it was away, all at once (warm_up.h).
static gboolean focus_in_cb(GtkWidget* widget, GdkEvent* event,
                            gpointer user_data) {
  main_thread_watch_focus(TRUE);
  warm_up_start();
  return FALSE;
}

static gboolean focus_out_cb(GtkWidget* widget, GdkEvent* event,
                             gpointer user_data) {
  main_thread_watch_focus(FALSE);
  return FALSE;
}

// GTK's themes fade the window's shadow for 0.2 s when the window loses
// the focus (Adwaita: "decoration:backdrop { transition: 200ms }"), and
// every step of the fade redraws the whole window, Flutter's view included:
// 13 redraws instead of one. Each redraw holds up the main thread, which
// the app's own code shares, so on some drivers the app stalled for up to
// 0.2 s each time another window was clicked. The shadow still changes,
// at once. VOXCORDIS_GTK_TRANSITIONS=1 keeps the fade, to compare.
static void drop_gtk_transitions(GtkWindow* window) {
  if (g_strcmp0(g_getenv("VOXCORDIS_GTK_TRANSITIONS"), "1") == 0) return;
  g_autoptr(GtkCssProvider) css = gtk_css_provider_new();
  gtk_css_provider_load_from_data(
      css, "window.voxcordis, window.voxcordis * { transition: none; }", -1,
      nullptr);
  gtk_style_context_add_provider_for_screen(
      gtk_window_get_screen(window), GTK_STYLE_PROVIDER(css),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  gtk_style_context_add_class(gtk_widget_get_style_context(GTK_WIDGET(window)),
                              "voxcordis");
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  if (self->window_made) {
    // A second launch lands here in the running copy: bring its window back
    // (out of the tray or the taskbar too) instead of opening another.
    GList* open_windows =
        gtk_application_get_windows(GTK_APPLICATION(application));
    if (!self->quitting && open_windows != nullptr) {
      gtk_window_present(GTK_WINDOW(open_windows->data));
      return;
    }
    // This copy is quitting, or its window is already gone: showing it again
    // would give a window that no longer works. Start afresh once it is gone.
    self->reopen = TRUE;
    return;
  }
  self->window_made = TRUE;

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // VoxCordis draws its own title bar unless "Use the system title bar" is
  // on (Settings > Appearance, kept as a flag file the app writes). For its
  // own bar the window needs a GTK header bar, even off GNOME: GTK then
  // draws the frame itself (shadow, resize edges) and the app hides the
  // header bar before the first frame.
  g_autofree gchar* system_bar_flag = g_build_filename(
      g_get_user_data_dir(), APPLICATION_ID, "system-title-bar", nullptr);
  gboolean own_bar = !g_file_test(system_bar_flag, G_FILE_TEST_EXISTS);

  // With the system's bar: a header bar on GNOME, where it is the usual
  // style. Elsewhere (KDE, tiling window managers) a traditional title bar,
  // so the window manager draws its own decorations, e.g. KDE's Breeze.
  const gchar* desktop = g_getenv("XDG_CURRENT_DESKTOP");
  gboolean use_header_bar =
      own_bar || (desktop != nullptr && strstr(desktop, "GNOME") != nullptr);
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (!own_bar && GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    use_header_bar = g_strcmp0(wm_name, "GNOME Shell") == 0;
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    if (!own_bar) gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "VoxCordis");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  }
  gtk_window_set_title(window, "VoxCordis");

  gtk_window_set_default_size(window, 1280, 820);
  g_signal_connect(window, "focus-in-event", G_CALLBACK(focus_in_cb), nullptr);
  g_signal_connect(window, "focus-out-event", G_CALLBACK(focus_out_cb),
                   nullptr);
  drop_gtk_transitions(window);

  // See-through window where a compositor allows it. Done here, before the
  // window is shown, rather than by flutter_acrylic: its Linux code hides and
  // re-shows the view, which leaves the keyboard focus nowhere.
  gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
  GdkScreen* rgba_screen = gtk_window_get_screen(window);
  GdkVisual* rgba_visual = gdk_screen_get_rgba_visual(rgba_screen);
  if (rgba_visual != nullptr && gdk_screen_is_composited(rgba_screen)) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
  }

  // Window and taskbar icon, shipped as a Flutter asset next to the binary.
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe != nullptr) {
    g_autofree gchar* dir = g_path_get_dirname(exe);
    g_autofree gchar* icon = g_build_filename(
        dir, "data", "flutter_assets", "assets", "brand", "app_icon.png",
        nullptr);
    gtk_window_set_icon_from_file(window, icon, nullptr);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);
  // VOXCORDIS_RENDERER=skia or =impeller picks Flutter's drawing engine,
  // to compare the two on one machine (release builds ignore Flutter's own
  // engine switches). Must be set before the view is made.
  const gchar* renderer = g_getenv("VOXCORDIS_RENDERER");
  if (renderer != nullptr) {
    if (g_ascii_strcasecmp(renderer, "skia") == 0) {
      fl_dart_project_set_enable_impeller(project, FALSE);
    } else if (g_ascii_strcasecmp(renderer, "impeller") == 0) {
      fl_dart_project_set_enable_impeller(project, TRUE);
    }
  }
  self->impeller = fl_dart_project_get_enable_impeller(project);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#00000000");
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
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "voxcordis/window", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel,
                                            window_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Waits until no other copy holds the app id on the session bus; whether it
// went within kWaitForQuitUs.
static gboolean wait_for_other_copy(GApplication* application) {
  GDBusConnection* bus = g_application_get_dbus_connection(application);
  if (bus == nullptr) return FALSE;
  const gint64 until = g_get_monotonic_time() + kWaitForQuitUs;
  while (g_get_monotonic_time() < until) {
    g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "NameHasOwner",
        g_variant_new("(s)", APPLICATION_ID), G_VARIANT_TYPE("(b)"),
        G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, nullptr);
    if (reply == nullptr) return FALSE;
    gboolean owned = TRUE;
    g_variant_get(reply, "(b)", &owned);
    if (!owned) return TRUE;
    g_usleep(100 * 1000);
  }
  return FALSE;
}

gboolean my_application_wants_restart(MyApplication* self) {
  return self->reopen;
}

void my_application_restart(MyApplication* self) {
  // The AppImage itself when run from one: after an update it is the new
  // version, and the files of this one go when this process ends.
  const gchar* appimage = g_getenv("APPIMAGE");
  g_autofree gchar* self_exe = g_file_read_link("/proc/self/exe", nullptr);
  const gchar* program = "/proc/self/exe";
  if (appimage != nullptr && appimage[0] != '\0') {
    program = appimage;
  } else if (self_exe != nullptr) {
    // By its own name, which is what the process is then listed as.
    program = self_exe;
  }
  g_autoptr(GPtrArray) argv = g_ptr_array_new();
  g_ptr_array_add(argv, const_cast<gchar*>(program));
  for (gchar** arg = self->dart_entrypoint_arguments;
       arg != nullptr && *arg != nullptr; arg++) {
    // Opened by hand: the window shows, even if the login item started the
    // copy that quit.
    if (strcmp(*arg, kStartHiddenArg) == 0) continue;
    g_ptr_array_add(argv, *arg);
  }
  g_ptr_array_add(argv, nullptr);
  // The bus connection (and the app id with it) closes with the exec.
  execv(program, reinterpret_cast<char* const*>(argv->pdata));
  g_warning("Could not start VoxCordis again: %s", g_strerror(errno));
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

  // The copy that is running is quitting (closing its model and chats takes
  // a few seconds): handing over to it would show a window that no longer
  // works. Wait for it to go, then start as the one copy.
  if (g_application_get_is_remote(application) &&
      g_action_group_has_action(G_ACTION_GROUP(application),
                                kQuittingAction)) {
    if (wait_for_other_copy(application)) {
      my_application_restart(self);  // Returns only if that failed.
    }
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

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
  g_clear_object(&self->window_channel);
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
                                     static_cast<GApplicationFlags>(0), nullptr));
}
