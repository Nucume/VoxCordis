#include "warm_up.h"

#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include <atomic>
#include <string>
#include <thread>
#include <vector>

namespace {

// A gap so a flurry of focus changes starts one warm-up, not one each.
constexpr gint64 kMinGapUs = 3 * G_USEC_PER_SEC;

std::atomic<bool> running{false};
std::atomic<gint64> last_start{0};

GMutex report_lock;
// What the last warm-up found; guarded by report_lock.
struct Found {
  gint64 at = 0;           // g_get_monotonic_time() when it started
  guint64 code_kb = 0;     // the app's code that wasn't in memory
  guint64 data_kb = 0;     // its heaps that were in swap
  guint64 swap_kb = 0;     // all of the process in swap
  gint64 took_us = 0;      // how long bringing them back took
} last;

struct Mapping {
  guintptr start;
  guintptr end;
  bool code;
  guint64 size_kb = 0;
  guint64 rss_kb = 0;
  guint64 swap_kb = 0;
};

bool ends_with(const std::string& s, const char* tail) {
  const size_t n = strlen(tail);
  return s.size() >= n && s.compare(s.size() - n, n, tail) == 0;
}

// The code Flutter runs every frame (the app and the engine) and the heaps
// it works in: what the first frames back in front wait for. Other
// libraries, mostly the system's or idle (the video player), stay as they
// are.
bool wanted(const std::string& name, const std::string& exe, bool* code) {
  if (name == exe || ends_with(name, "/libapp.so") ||
      ends_with(name, "/libflutter_linux_gtk.so")) {
    *code = true;
    return true;
  }
  if (name == "[heap]" || name.rfind("[anon:dart-", 0) == 0) {
    *code = false;
    return true;
  }
  return false;
}

guint64 kb_field(const char* line, const char* key) {
  const size_t n = strlen(key);
  if (strncmp(line, key, n) != 0) return G_MAXUINT64;
  return g_ascii_strtoull(line + n, nullptr, 10);
}

std::vector<Mapping> read_mappings(const std::string& exe) {
  std::vector<Mapping> found;
  FILE* f = fopen("/proc/self/smaps", "re");
  if (f == nullptr) return found;
  char line[4096];
  Mapping* current = nullptr;
  while (fgets(line, sizeof line, f) != nullptr) {
    unsigned long start = 0, end = 0;
    char perms[8] = {0};
    int name_at = 0;
    // A mapping's first line: "start-end perms offset dev inode   name".
    if (sscanf(line, "%lx-%lx %7s %*s %*s %*s %n", &start, &end, perms,
               &name_at) == 3 &&
        name_at > 0) {
      current = nullptr;
      std::string name(line + name_at);
      while (!name.empty() && (name.back() == '\n' || name.back() == ' ')) {
        name.pop_back();
      }
      bool code = false;
      if (perms[0] == 'r' && wanted(name, exe, &code)) {
        found.push_back({start, end, code});
        current = &found.back();
      }
      continue;
    }
    if (current == nullptr) continue;
    guint64 v;
    if ((v = kb_field(line, "Size:")) != G_MAXUINT64) current->size_kb = v;
    if ((v = kb_field(line, "Rss:")) != G_MAXUINT64) current->rss_kb = v;
    if ((v = kb_field(line, "Swap:")) != G_MAXUINT64) current->swap_kb = v;
  }
  fclose(f);
  return found;
}

guint64 process_swap_kb() {
  FILE* f = fopen("/proc/self/status", "re");
  if (f == nullptr) return 0;
  char line[256];
  guint64 kb = 0;
  while (fgets(line, sizeof line, f) != nullptr) {
    guint64 v = kb_field(line, "VmSwap:");
    if (v != G_MAXUINT64) kb = v;
  }
  fclose(f);
  return kb;
}

void warm_up(std::string exe) {
  const gint64 began = g_get_monotonic_time();
  Found now;
  now.at = began;
  now.swap_kb = process_swap_kb();
  for (const Mapping& m : read_mappings(exe)) {
    if (m.code) {
      now.code_kb += m.size_kb > m.rss_kb ? m.size_kb - m.rss_kb : 0;
    } else {
      now.data_kb += m.swap_kb;
    }
    // Only where something is missing: for code that starts reading the
    // whole file ahead; for the heaps it reads back what is in swap.
    // Advice only: a range freed meanwhile just fails.
    if ((m.code && m.rss_kb < m.size_kb) || (!m.code && m.swap_kb > 0)) {
      madvise(reinterpret_cast<void*>(m.start), m.end - m.start,
              MADV_WILLNEED);
    }
  }
  now.took_us = g_get_monotonic_time() - began;
  g_mutex_lock(&report_lock);
  last = now;
  g_mutex_unlock(&report_lock);
  running = false;
}

}  // namespace

void warm_up_start() {
  const gchar* off = g_getenv("VOXCORDIS_WARM_UP");
  if (off != nullptr && strcmp(off, "0") == 0) return;
  const gint64 now = g_get_monotonic_time();
  if (now - last_start.load() < kMinGapUs) return;
  bool expected = false;
  if (!running.compare_exchange_strong(expected, true)) return;
  last_start = now;
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  std::thread(warm_up, std::string(exe != nullptr ? exe : "")).detach();
}

gchar* warm_up_report() {
  g_mutex_lock(&report_lock);
  const Found found = last;
  g_mutex_unlock(&report_lock);
  if (found.at == 0) return nullptr;
  const gint64 ago_s = (g_get_monotonic_time() - found.at) / G_USEC_PER_SEC;
  if (found.code_kb < 1024 && found.data_kb < 1024) {
    return g_strdup_printf(
        "Back in front %" G_GINT64_FORMAT
        " s ago: everything was still in memory",
        ago_s);
  }
  return g_strdup_printf(
      "Back in front %" G_GINT64_FORMAT " s ago: fetched %" G_GUINT64_FORMAT
      " MB of code and %" G_GUINT64_FORMAT
      " MB of data back into memory in %" G_GINT64_FORMAT
      " ms (VoxCordis had %" G_GUINT64_FORMAT " MB in swap)",
      ago_s, found.code_kb / 1024, found.data_kb / 1024,
      found.took_us / 1000, found.swap_kb / 1024);
}
