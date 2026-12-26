// Moves a running BloodCap to a newly installed one: the app reopens, and an agent's helper carries on in place.
#import "common.h"
#include <mach-o/dyld.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <sys/stat.h>
#include <unistd.h>

extern char **environ;
static char g_exe[4096];
static struct stat g_was;
static CGRect g_place; // where the main window goes once it is there

// As early as possible, so that a version installed right after the start is noticed too.
__attribute__((constructor)) static void Remember(void) {
  uint32_t cap = sizeof g_exe;
  // A build outside an app is overwritten in place, and might be only half written.
  if (_NSGetExecutablePath(g_exe, &cap) || !strstr(g_exe, ".app/Contents/MacOS/") || stat(g_exe, &g_was)) g_exe[0] = 0;
}

uint32_t bs_newer(void) {
  struct stat now;
  return g_exe[0] && stat(g_exe, &now) == 0 && (now.st_ino != g_was.st_ino || now.st_dev != g_was.st_dev);
}

uint32_t bs_input_waits(uint32_t ms) {
  struct pollfd p = { .fd = STDIN_FILENO, .events = POLLIN };
  return poll(&p, 1, (int)ms) != 0;
}

void bs_become(void) {
  sigset_t none;
  sigemptyset(&none);
  pthread_sigmask(SIG_SETMASK, &none, NULL);
  execv(g_exe, (char *[]){ g_exe, "mcp", "updated", NULL });
}

double bs_untouched(void) {
  if (!NSApp.active) return 1e6;
  return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType);
}

static NSWindow *Main(void) {
  for (NSWindow *w in NSApp.windows) if (w.canBecomeMainWindow && (w.visible || w.miniaturized)) return w;
  return nil;
}

size_t bs_window_place(uint8_t *out, size_t cap) {
  NSWindow *w = Main();
  NSRect r = w ? w.frame : NSZeroRect;
  return BSOutJson(@{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"w": @(r.size.width), @"h": @(r.size.height), @"front": @(NSApp.active) }, out, cap);
}

void bs_window_put(double x, double y, double w, double h) { g_place = CGRectMake(x, y, w, h); }

void BSPlaceWindow(void) {
  if (g_place.size.width <= 0) return;
  NSWindow *w = Main();
  if (!w) return;
  // The screen it was on may be gone.
  for (NSScreen *s in NSScreen.screens) if (NSIntersectsRect(s.visibleFrame, g_place)) { [w setFrame:g_place display:YES]; break; }
  g_place = CGRectZero;
}

int32_t bs_reopen(uint32_t front) {
  NSString *app = [@(g_exe) componentsSeparatedByString:@"/Contents/MacOS/"].firstObject;
  // Waits for this one to be gone, for 30 s at most, and opens the app as Finder would.
  NSString *script = @"i=0; while kill -0 \"$1\" 2>/dev/null; do [ $i -lt 300 ] || exit 1; i=$((i+1)); sleep 0.1; done; shift; exec /usr/bin/open \"$@\"";
  NSMutableArray<NSString *> *args = [@[@"/bin/sh", @"-c", script, @"sh", @(getpid()).stringValue, @"-n"] mutableCopy];
  if (!front) [args addObject:@"-g"];
  for (NSString *k in @[@"BLOODCAP_HOME", @"BLOODCAP_TRASH", @"BLOODCAP_FILM"]) {
    NSString *v = NSProcessInfo.processInfo.environment[k];
    if (v) [args addObjectsFromArray:@[@"--env", [NSString stringWithFormat:@"%@=%@", k, v]]];
  }
  [args addObject:app];
  char *argv[32] = { 0 };
  for (NSUInteger i = 0; i < args.count; i++) argv[i] = (char *)args[i].UTF8String;
  posix_spawnattr_t how;
  posix_spawnattr_init(&how);
  posix_spawnattr_setflags(&how, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);
  pid_t pid;
  int bad = posix_spawn(&pid, "/bin/sh", NULL, &how, argv, environ);
  posix_spawnattr_destroy(&how);
  return bad;
}
