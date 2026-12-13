#include <stdlib.h>

#include "main_thread_watch.h"
#include "my_application.h"

int main(int argc, char** argv) {
  // WebKitGTK's DMA-BUF renderer can break the Wayland connection the
  // whole app shares (GTK then quits with "Error 71 (Protocol error)"),
  // notably on NVIDIA. The Soulkyn browser window doesn't need it. Set
  // before any thread starts; a value the user set wins.
  setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", 0);
  // Open and Save dialogs from the desktop itself (xdg-desktop-portal):
  // KDE's own file dialog on Plasma, GNOME's on GNOME, instead of GTK's
  // generic one everywhere. GTK falls back to its own where no portal runs.
  setenv("GTK_USE_PORTAL", "1", 0);

  // Notes where the main thread (GTK's and the app's) gets held up, for
  // Settings > Logs > Speed.
  main_thread_watch_start();

  g_autoptr(MyApplication) app = my_application_new();
  int status = g_application_run(G_APPLICATION(app), argc, argv);
  // Opened again while it was quitting: start afresh as the one copy.
  if (my_application_wants_restart(app)) my_application_restart(app);
  // Let go of the app id at once, so a new launch starts its own copy
  // rather than handing over to this one while it finishes closing.
  GDBusConnection* bus = g_application_get_dbus_connection(G_APPLICATION(app));
  if (bus != nullptr) g_dbus_connection_close_sync(bus, nullptr, nullptr);
  return status;
}
