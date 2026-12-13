#ifndef RUNNER_MAIN_THREAD_WATCH_H_
#define RUNNER_MAIN_THREAD_WATCH_H_

#include <flutter_linux/flutter_linux.h>
#include <glib.h>

// Since Flutter 3.3x the app's Dart code runs on the same thread as GTK, so
// anything that holds GTK up (drawing the window, a slow driver call) holds
// the app up too, and the next frame waits. This notices when the main
// thread spends more than a frame's worth of time away from its idle wait,
// and notes where it was: the system call it waited in, what that call was
// waiting on, and the libraries on its stack. GTK's own warnings are kept
// too. Settings > Logs > Speed shows both.
//
// The cost while nothing is stuck is two timer calls per main loop turn: a
// one-shot timer is armed when the loop wakes and disarmed when it goes back
// to sleep, and only fires (on a thread of its own) when the loop is still
// busy by then.

// Starts watching. Call on the main thread before the main loop runs.
// VOXCORDIS_MAIN_THREAD_WATCH=0 leaves it off; a number of milliseconds
// notes shorter or only longer stretches than the usual 100.
void main_thread_watch_start();

// The window gained (TRUE) or lost (FALSE) the keyboard focus.
void main_thread_watch_focus(gboolean focused);

// Stuck stretches and GTK warnings since the last call, as a map:
// "stalls": list of maps with "start" (monotonic microseconds, the clock of
// Dart's Timeline.now), "length" (microseconds), "focusOut"/"focusIn" (when
// the window last lost or gained focus before it, if known) and "samples"
// (list of strings); "warnings": list of maps with "at" and "text".
FlValue* main_thread_watch_take();

#endif  // RUNNER_MAIN_THREAD_WATCH_H_
