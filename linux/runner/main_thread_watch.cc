#include "main_thread_watch.h"

#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <semaphore.h>
#include <signal.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <utility>
#include <vector>

#ifndef sigev_notify_thread_id
#define sigev_notify_thread_id _sigev_un._tid
#endif

namespace {

// Stretches this long are kept (the Speed log's slow frames start at
// 100 ms too; VOXCORDIS_MAIN_THREAD_WATCH=<ms> sets another length). The
// first look comes a little before that, then one every kAgainUs, up to
// kMaxSamples looks per stretch.
gint64 keep_us = 100000;
gint64 first_look_us = 80000;
constexpr gint64 kAgainUs = 60000;
constexpr size_t kMaxSamples = 4;
constexpr size_t kKeepStalls = 20;
constexpr size_t kKeepWarnings = 20;
// How much of the main thread's stack is searched for return addresses,
// and how many are kept.
constexpr size_t kStackBytes = 96 * 1024;
constexpr size_t kMaxFrames = 14;

pid_t main_tid = 0;
GPollFunc default_poll = nullptr;
timer_t timer;
std::atomic<bool> timer_ready{false};
int timer_signal = 0;

// A main thread that is working (not in a system call) shows nothing in
// /proc, so the watchdog sends it grab_signal: the handler notes where it
// was and copies the top of its stack. 0 when that is not set up.
int grab_signal = 0;
uintptr_t main_stack_top = 0;
enum GrabState : int { kGrabIdle, kGrabAsked, kGrabCopying, kGrabDone };
std::atomic<int> grab_state{kGrabIdle};
sem_t grab_done;
uintptr_t grab_pc = 0;
uintptr_t grab_lr = 0;
size_t grab_count = 0;

// Main loop wake-ups so far, and when the current one began (0 while the
// loop sleeps in poll).
std::atomic<guint64> turn{0};
std::atomic<gint64> busy_since{0};
std::atomic<gint64> focus_out_at{0};
std::atomic<gint64> focus_in_at{0};

struct Stall {
  gint64 start;
  gint64 length;
  gint64 focus_out;
  gint64 focus_in;
  std::vector<std::string> samples;
};

struct Warning {
  gint64 at;
  std::string text;
};

GMutex mutex;
// Guarded by mutex.
guint64 samples_turn = 0;
std::vector<std::string> samples;
std::vector<Stall> stalls;
std::vector<Warning> warnings;

pid_t current_tid() {
  return static_cast<pid_t>(syscall(SYS_gettid));
}

// Arms the one-shot timer for |us| from now; 0 disarms it.
void set_timer(gint64 us) {
  struct itimerspec spec = {};
  spec.it_value.tv_sec = us / G_USEC_PER_SEC;
  spec.it_value.tv_nsec = (us % G_USEC_PER_SEC) * 1000;
  timer_settime(timer, 0, &spec, nullptr);
}

// GLib calls this instead of poll(): the time between two calls is time
// the main thread spent working.
gint watch_poll(GPollFD* fds, guint nfds, gint timeout) {
  const bool armed = timer_ready.load(std::memory_order_acquire);
  const gint64 since = busy_since.exchange(0);
  if (armed) set_timer(0);
  if (since != 0) {
    const gint64 length = g_get_monotonic_time() - since;
    if (length >= keep_us) {
      Stall stall{since, length, focus_out_at.load(), focus_in_at.load(), {}};
      g_mutex_lock(&mutex);
      if (samples_turn == turn.load()) stall.samples.swap(samples);
      stalls.push_back(std::move(stall));
      if (stalls.size() > kKeepStalls) stalls.erase(stalls.begin());
      g_mutex_unlock(&mutex);
    }
  }
  const gint result = default_poll(fds, nfds, timeout);
  // GLib reads errno after a failed poll (EINTR is fine, others warn).
  const int poll_errno = errno;
  turn.fetch_add(1);
  busy_since.store(g_get_monotonic_time());
  if (armed) set_timer(first_look_us);
  errno = poll_errno;
  return result;
}

std::string read_file(const char* path) {
  std::string text;
  FILE* file = fopen(path, "re");
  if (file == nullptr) return text;
  char buffer[8192];
  size_t got;
  while ((got = fread(buffer, 1, sizeof(buffer), file)) > 0) {
    text.append(buffer, got);
  }
  fclose(file);
  return text;
}

const char* syscall_name(long number) {
#if defined(__x86_64__)
  switch (number) {
    case 0: return "read";
    case 1: return "write";
    case 3: return "close";
    case 7: return "poll";
    case 9: return "mmap";
    case 11: return "munmap";
    case 16: return "ioctl";
    case 17: return "pread64";
    case 19: return "readv";
    case 20: return "writev";
    case 23: return "select";
    case 35: return "nanosleep";
    case 46: return "sendmsg";
    case 47: return "recvmsg";
    case 61: return "wait4";
    case 202: return "futex";
    case 230: return "clock_nanosleep";
    case 232: return "epoll_wait";
    case 257: return "openat";
    case 270: return "pselect6";
    case 271: return "ppoll";
    case 281: return "epoll_pwait";
  }
#elif defined(__aarch64__)
  switch (number) {
    case 22: return "epoll_pwait";
    case 29: return "ioctl";
    case 56: return "openat";
    case 57: return "close";
    case 63: return "read";
    case 64: return "write";
    case 73: return "ppoll";
    case 98: return "futex";
    case 101: return "nanosleep";
    case 115: return "clock_nanosleep";
    case 211: return "sendmsg";
    case 212: return "recvmsg";
    case 215: return "munmap";
    case 222: return "mmap";
  }
#endif
  return nullptr;
}

// Whether the call's first argument is a file descriptor.
bool takes_fd(const char* name) {
  static const char* const kFdCalls[] = {
      "read",  "write",   "close",   "ioctl",      "pread64",
      "readv", "writev",  "sendmsg", "recvmsg",    "epoll_wait",
      "epoll_pwait"};
  for (const char* call : kFdCalls) {
    if (strcmp(name, call) == 0) return true;
  }
  return false;
}

// What a file descriptor is: a device such as /dev/nvidia0, a socket (the
// display server or D-Bus), a pipe.
std::string fd_name(long fd) {
  char link[64];
  snprintf(link, sizeof(link), "/proc/self/fd/%ld", fd);
  char target[256];
  ssize_t got = readlink(link, target, sizeof(target) - 1);
  if (got <= 0) return "fd " + std::to_string(fd);
  target[got] = '\0';
  return target;
}

// Reads this process's own memory without faulting on unmapped pages.
size_t read_memory(uintptr_t from, void* into, size_t length) {
  struct iovec local = {into, length};
  struct iovec remote = {reinterpret_cast<void*>(from), length};
  ssize_t got = process_vm_readv(getpid(), &local, 1, &remote, 1, 0);
  return got > 0 ? static_cast<size_t>(got) : 0;
}

struct CodeRange {
  uintptr_t start;
  uintptr_t end;
  // File offset of start, and the file's name (empty for anonymous memory).
  uintptr_t offset;
  std::string file;
};

// Executable mappings, sorted, and the end of the mapping holding |sp|.
std::vector<CodeRange> code_ranges(uintptr_t sp, uintptr_t* stack_end) {
  std::vector<CodeRange> ranges;
  std::string maps = read_file("/proc/self/maps");
  size_t at = 0;
  while (at < maps.size()) {
    size_t end_of_line = maps.find('\n', at);
    if (end_of_line == std::string::npos) end_of_line = maps.size();
    std::string line = maps.substr(at, end_of_line - at);
    at = end_of_line + 1;
    uintptr_t start = 0, end = 0, offset = 0;
    char perms[8] = {};
    int path_at = 0;
    if (sscanf(line.c_str(),
               "%" SCNxPTR "-%" SCNxPTR " %7s %" SCNxPTR " %*s %*s %n", &start,
               &end, perms, &offset, &path_at) != 4) {
      continue;
    }
    if (sp >= start && sp < end) *stack_end = end;
    if (perms[2] != 'x') continue;
    std::string file;
    if (path_at > 0 && static_cast<size_t>(path_at) < line.size()) {
      file = line.substr(path_at);
      const size_t slash = file.rfind('/');
      if (slash != std::string::npos) file = file.substr(slash + 1);
    }
    ranges.push_back({start, end, offset, std::move(file)});
  }
  std::sort(ranges.begin(), ranges.end(),
            [](const CodeRange& a, const CodeRange& b) {
              return a.start < b.start;
            });
  return ranges;
}

const CodeRange* range_of(const std::vector<CodeRange>& ranges,
                          uintptr_t address) {
  auto it = std::upper_bound(
      ranges.begin(), ranges.end(), address,
      [](uintptr_t a, const CodeRange& r) { return a < r.start; });
  if (it == ranges.begin()) return nullptr;
  --it;
  return address < it->end ? &*it : nullptr;
}

// Whether |address| looks like a return address: the instruction before it
// is a call. Data that happens to point into code is skipped that way.
bool after_call(const CodeRange& range, uintptr_t address) {
#if defined(__x86_64__)
  if (address < range.start + 7) return false;
  uint8_t before[7];
  if (read_memory(address - 7, before, sizeof(before)) != sizeof(before)) {
    return false;
  }
  // before[6] is the byte just ahead of |address|.
  if (before[2] == 0xE8) return true;  // call rel32
  auto indirect = [&](int at) {
    return before[at] == 0xFF && ((before[at + 1] >> 3) & 7) == 2;
  };
  return indirect(5) || indirect(4) || indirect(1) || indirect(0);
#else
  return true;
#endif
}

// "file+0xoffset symbol+0xoffset". |range|, when known, names code that the
// dynamic linker did not load (the Dart program, libapp.so, maps itself).
std::string describe_address(uintptr_t address,
                             const CodeRange* range = nullptr) {
  Dl_info info = {};
  char text[256];
  if (dladdr(reinterpret_cast<void*>(address), &info) == 0 ||
      info.dli_fname == nullptr) {
    if (range != nullptr && !range->file.empty()) {
      snprintf(text, sizeof(text), "%s+0x%" PRIxPTR, range->file.c_str(),
               address - range->start + range->offset);
    } else {
      snprintf(text, sizeof(text), "0x%" PRIxPTR, address);
    }
    return text;
  }
  const char* file = strrchr(info.dli_fname, '/');
  file = file != nullptr ? file + 1 : info.dli_fname;
  const uintptr_t base = reinterpret_cast<uintptr_t>(info.dli_fbase);
  if (info.dli_sname != nullptr && info.dli_saddr != nullptr) {
    snprintf(text, sizeof(text), "%s+0x%" PRIxPTR " %s+0x%" PRIxPTR, file,
             address - base, info.dli_sname,
             address - reinterpret_cast<uintptr_t>(info.dli_saddr));
  } else {
    snprintf(text, sizeof(text), "%s+0x%" PRIxPTR, file, address - base);
  }
  return text;
}

// The likely callers among |words| (a copy of the stack, innermost first).
std::string callers_in(const uintptr_t* words,
                       size_t count,
                       const std::vector<CodeRange>& ranges) {
  std::string text;
  size_t frames = 0;
  std::string last;
  for (size_t i = 0; i < count; i++) {
    const uintptr_t word = words[i];
    const CodeRange* range = range_of(ranges, word);
    if (range == nullptr || !after_call(*range, word)) continue;
    std::string frame = describe_address(word, range);
    if (frame == last) continue;
    last = frame;
    if (!text.empty()) text += " < ";
    text += frame;
    if (++frames == kMaxFrames) break;
  }
  return text;
}

// The likely callers on the stack above |sp|, innermost first.
std::string stack_from(uintptr_t sp) {
  uintptr_t stack_end = 0;
  std::vector<CodeRange> ranges = code_ranges(sp, &stack_end);
  if (stack_end <= sp) return "";
  size_t length = std::min<size_t>(kStackBytes, stack_end - sp);
  std::vector<uintptr_t> words(length / sizeof(uintptr_t));
  size_t got = read_memory(sp, words.data(), words.size() * sizeof(uintptr_t));
  return callers_in(words.data(), got / sizeof(uintptr_t), ranges);
}

uintptr_t grab_words[kStackBytes / sizeof(uintptr_t)];

// Runs on the main thread when the watchdog sends grab_signal. Only
// async-signal-safe calls here.
void on_grab(int, siginfo_t*, void* context) {
  const int saved_errno = errno;
  int asked = kGrabAsked;
  if (static_cast<pid_t>(syscall(SYS_gettid)) == main_tid &&
      grab_state.compare_exchange_strong(asked, kGrabCopying)) {
    const auto* machine = &static_cast<ucontext_t*>(context)->uc_mcontext;
#if defined(__x86_64__)
    const uintptr_t sp = static_cast<uintptr_t>(machine->gregs[REG_RSP]);
    grab_pc = static_cast<uintptr_t>(machine->gregs[REG_RIP]);
    grab_lr = 0;
#elif defined(__aarch64__)
    const uintptr_t sp = static_cast<uintptr_t>(machine->sp);
    grab_pc = static_cast<uintptr_t>(machine->pc);
    grab_lr = static_cast<uintptr_t>(machine->regs[30]);
#endif
    grab_count = 0;
    // Everything from sp up to the top of the main stack is mapped.
    if (sp != 0 && sp < main_stack_top && main_stack_top - sp < (64u << 20)) {
      const size_t length =
          std::min<size_t>(sizeof(grab_words), main_stack_top - sp) &
          ~(sizeof(uintptr_t) - 1);
      memcpy(grab_words, reinterpret_cast<const void*>(sp), length);
      grab_count = length / sizeof(uintptr_t);
    }
    grab_state.store(kGrabDone);
    sem_post(&grab_done);
  }
  errno = saved_errno;
}

// Where the working main thread is: its current function, then its callers.
// Empty when it could not be asked in time.
std::string grab_working_stack() {
  if (grab_signal == 0) return "";
  while (sem_trywait(&grab_done) == 0) {
  }
  int idle = kGrabIdle;
  if (!grab_state.compare_exchange_strong(idle, kGrabAsked)) return "";
  if (syscall(SYS_tgkill, getpid(), main_tid, grab_signal) != 0) {
    grab_state.store(kGrabIdle);
    return "";
  }
  struct timespec until;
  clock_gettime(CLOCK_MONOTONIC, &until);
  until.tv_nsec += 30 * 1000 * 1000;
  if (until.tv_nsec >= 1000000000L) {
    until.tv_sec += 1;
    until.tv_nsec -= 1000000000L;
  }
  while (sem_clockwait(&grab_done, CLOCK_MONOTONIC, &until) != 0) {
    if (errno == EINTR) continue;
    // Not handled in time (signals blocked for now): stand the ask down,
    // unless the handler has just started on it.
    int asked = kGrabAsked;
    if (grab_state.compare_exchange_strong(asked, kGrabIdle)) return "";
    sem_wait(&grab_done);
    break;
  }
  uintptr_t stack_end = 0;
  std::vector<CodeRange> ranges = code_ranges(0, &stack_end);
  std::string text = describe_address(grab_pc, range_of(ranges, grab_pc));
  if (grab_lr != 0) {
    text += " < " + describe_address(grab_lr, range_of(ranges, grab_lr));
  }
  std::string callers = callers_in(grab_words, grab_count, ranges);
  if (!callers.empty()) text += " < " + callers;
  grab_state.store(kGrabIdle);
  return text;
}

// What the main thread is doing right now, |busy_us| into a busy stretch.
std::string look(gint64 busy_us) {
  char head[64];
  snprintf(head, sizeof(head), "+%" G_GINT64_FORMAT " ms: ", busy_us / 1000);
  std::string text = head;

  char path[64];
  snprintf(path, sizeof(path), "/proc/self/task/%d/stat", main_tid);
  std::string stat = read_file(path);
  size_t close = stat.rfind(')');
  char state = close != std::string::npos && close + 2 < stat.size()
                   ? stat[close + 2]
                   : '?';

  snprintf(path, sizeof(path), "/proc/self/task/%d/syscall", main_tid);
  std::string call = read_file(path);
  if (call.rfind("running", 0) == 0 || state == 'R') {
    text += "working (not waiting on anything)";
    std::string stack = grab_working_stack();
    if (!stack.empty()) text += "; " + stack;
    return text;
  }
  long number = -1;
  unsigned long args[6] = {};
  uintptr_t sp = 0, pc = 0;
  int fields = sscanf(call.c_str(),
                      "%ld %lx %lx %lx %lx %lx %lx %" SCNxPTR " %" SCNxPTR,
                      &number, &args[0], &args[1], &args[2], &args[3],
                      &args[4], &args[5], &sp, &pc);
  if (fields == 3 && number == -1) {
    // Blocked, but not in a system call (e.g. a page fault): the line is
    // "-1 sp pc".
    sscanf(call.c_str(), "%ld %" SCNxPTR " %" SCNxPTR, &number, &sp, &pc);
    text += state == 'D' ? "waiting for the disk or swap" : "waiting";
  } else if (fields == 9) {
    const char* name = syscall_name(number);
    if (name == nullptr) {
      text += "waiting in system call " + std::to_string(number);
    } else if (strcmp(name, "futex") == 0) {
      text += "waiting for another thread (futex)";
    } else if (strcmp(name, "poll") == 0 || strcmp(name, "ppoll") == 0) {
      text += std::string("waiting in ") + name;
      struct PolledFd {
        int fd;
        short events;
        short revents;
      } polled[4] = {};
      size_t count = std::min<unsigned long>(args[1], 4);
      size_t got = read_memory(args[0], polled, count * sizeof(polled[0]));
      for (size_t i = 0; i < got / sizeof(polled[0]); i++) {
        text += (i == 0 ? " on " : ", ") + fd_name(polled[i].fd);
      }
    } else {
      text += std::string("waiting in ") + name;
      if (takes_fd(name)) text += " on " + fd_name(static_cast<long>(args[0]));
    }
    if (state == 'D') text += " (uninterruptible)";
  } else {
    return text + "state " + std::string(1, state);
  }
  std::string stack = stack_from(sp);
  if (pc != 0) {
    std::string at = describe_address(pc);
    stack = stack.empty() ? at : at + " < " + stack;
  }
  if (!stack.empty()) text += "; " + stack;
  return text;
}

gpointer watchdog(gpointer) {
  sigset_t set;
  sigemptyset(&set);
  sigaddset(&set, timer_signal);
  pthread_sigmask(SIG_BLOCK, &set, nullptr);
  struct sigevent event = {};
  event.sigev_notify = SIGEV_THREAD_ID;
  event.sigev_signo = timer_signal;
  event.sigev_notify_thread_id = current_tid();
  if (timer_create(CLOCK_MONOTONIC, &event, &timer) != 0) return nullptr;
  timer_ready.store(true, std::memory_order_release);
  while (true) {
    siginfo_t info;
    if (sigwaitinfo(&set, &info) < 0) continue;
    const guint64 this_turn = turn.load();
    const gint64 since = busy_since.load();
    if (since == 0) continue;
    const gint64 busy = g_get_monotonic_time() - since;
    // A second look armed for a stretch that has since ended.
    if (busy < first_look_us * 7 / 8) continue;
    std::string text = look(busy);
    bool again = false;
    g_mutex_lock(&mutex);
    if (turn.load() == this_turn && busy_since.load() == since) {
      if (samples_turn != this_turn) {
        samples.clear();
        samples_turn = this_turn;
      }
      samples.push_back(std::move(text));
      again = samples.size() < kMaxSamples;
    }
    g_mutex_unlock(&mutex);
    if (again && turn.load() == this_turn) set_timer(kAgainUs);
  }
  return nullptr;
}

void on_log(const gchar* domain,
            GLogLevelFlags level,
            const gchar* message,
            gpointer) {
  Warning warning{g_get_monotonic_time(), ""};
  if (domain != nullptr) warning.text = std::string(domain) + ": ";
  if (message != nullptr) warning.text += message;
  if (warning.text.size() > 300) warning.text.resize(300);
  g_mutex_lock(&mutex);
  warnings.push_back(std::move(warning));
  if (warnings.size() > kKeepWarnings) warnings.erase(warnings.begin());
  g_mutex_unlock(&mutex);
  g_log_default_handler(domain, level, message, nullptr);
}

// Installs on_grab for SIGRTMIN+7 unless something else already uses it.
void set_up_grab() {
  const int signal = SIGRTMIN + 7;
  if (signal > SIGRTMAX) return;
  uintptr_t top = 0;
  int marker = 0;
  code_ranges(reinterpret_cast<uintptr_t>(&marker), &top);
  if (top == 0) return;
  struct sigaction current = {};
  if (sigaction(signal, nullptr, &current) != 0 ||
      (current.sa_flags & SA_SIGINFO) != 0 || current.sa_handler != SIG_DFL) {
    return;
  }
  if (sem_init(&grab_done, 0, 0) != 0) return;
  struct sigaction action = {};
  action.sa_sigaction = on_grab;
  action.sa_flags = SA_SIGINFO | SA_RESTART;
  sigemptyset(&action.sa_mask);
  if (sigaction(signal, &action, nullptr) != 0) return;
  main_stack_top = top;
  grab_signal = signal;
}

}  // namespace

void main_thread_watch_start() {
  const gchar* setting = g_getenv("VOXCORDIS_MAIN_THREAD_WATCH");
  if (setting != nullptr) {
    const gint64 ms = g_ascii_strtoll(setting, nullptr, 10);
    if (ms <= 0) return;
    keep_us = MAX(ms, 20) * 1000;
    first_look_us = keep_us * 4 / 5;
  }
  if (default_poll != nullptr) return;
  main_tid = current_tid();
  const GLogLevelFlags levels = static_cast<GLogLevelFlags>(
      G_LOG_LEVEL_WARNING | G_LOG_LEVEL_CRITICAL);
  // Flutter's own warnings (such as "Timed out waiting for OpenGL frame")
  // have no domain.
  for (const gchar* domain : {static_cast<const gchar*>(nullptr), "Gtk",
                              "Gdk", "GLib", "GLib-GObject"}) {
    g_log_set_handler(domain, levels, on_log, nullptr);
  }
  timer_signal = SIGRTMIN + 6;
  if (timer_signal > SIGRTMAX) return;
  set_up_grab();
  GMainContext* context = g_main_context_default();
  default_poll = g_main_context_get_poll_func(context);
  g_main_context_set_poll_func(context, watch_poll);
  g_thread_unref(g_thread_new("main-thread-watch", watchdog, nullptr));
}

void main_thread_watch_focus(gboolean focused) {
  (focused ? focus_in_at : focus_out_at).store(g_get_monotonic_time());
}

FlValue* main_thread_watch_take() {
  std::vector<Stall> taken_stalls;
  std::vector<Warning> taken_warnings;
  g_mutex_lock(&mutex);
  taken_stalls.swap(stalls);
  taken_warnings.swap(warnings);
  g_mutex_unlock(&mutex);

  FlValue* result = fl_value_new_map();
  FlValue* stall_list = fl_value_new_list();
  for (const Stall& stall : taken_stalls) {
    FlValue* entry = fl_value_new_map();
    fl_value_set_string_take(entry, "start", fl_value_new_int(stall.start));
    fl_value_set_string_take(entry, "length", fl_value_new_int(stall.length));
    fl_value_set_string_take(entry, "focusOut",
                             fl_value_new_int(stall.focus_out));
    fl_value_set_string_take(entry, "focusIn",
                             fl_value_new_int(stall.focus_in));
    FlValue* sample_list = fl_value_new_list();
    for (const std::string& sample : stall.samples) {
      fl_value_append_take(sample_list, fl_value_new_string(sample.c_str()));
    }
    fl_value_set_string_take(entry, "samples", sample_list);
    fl_value_append_take(stall_list, entry);
  }
  fl_value_set_string_take(result, "stalls", stall_list);
  FlValue* warning_list = fl_value_new_list();
  for (const Warning& warning : taken_warnings) {
    FlValue* entry = fl_value_new_map();
    fl_value_set_string_take(entry, "at", fl_value_new_int(warning.at));
    fl_value_set_string_take(entry, "text",
                             fl_value_new_string(warning.text.c_str()));
    fl_value_append_take(warning_list, entry);
  }
  fl_value_set_string_take(result, "warnings", warning_list);
  return result;
}
