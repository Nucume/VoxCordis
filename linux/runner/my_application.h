#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication,
                     my_application,
                     MY,
                     APPLICATION,
                     GtkApplication)

/**
 * my_application_new:
 *
 * Creates a new Flutter-based application.
 *
 * Returns: a new #MyApplication.
 */
MyApplication* my_application_new();

/**
 * my_application_wants_restart:
 *
 * Whether VoxCordis was opened again while this copy was quitting, so it
 * should start afresh once the main loop has ended.
 */
gboolean my_application_wants_restart(MyApplication* self);

/**
 * my_application_restart:
 *
 * Replaces this process with a fresh VoxCordis (same arguments, window
 * shown). Returns only if that failed.
 */
void my_application_restart(MyApplication* self);

#endif  // FLUTTER_MY_APPLICATION_H_
