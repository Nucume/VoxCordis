#ifndef RUNNER_WARM_UP_H_
#define RUNNER_WARM_UP_H_

#include <glib.h>

// When the window comes back to the front (Alt+Tab, a click, out of the
// tray), asks the kernel on a thread of its own to bring the app's code and
// its busiest memory back into RAM at once, if memory pressure moved them
// out (to swap, or dropped the code to read again from disk or, for an
// AppImage, through its FUSE mount). Without it, the first frames fetch
// them a page at a time, thousands of times, which can take seconds.
//
// At most one at a time and one every few seconds. VOXCORDIS_WARM_UP=0
// turns it off, to compare.
void warm_up_start();

// What the last warm-up found, for Settings > Logs > Speed, or nullptr if
// none ran yet. Free with g_free.
gchar* warm_up_report();

#endif  // RUNNER_WARM_UP_H_
