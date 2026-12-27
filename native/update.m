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

// ---- fetching a new version ----

static NSDictionary *g_update; // {state, version, error}. Main thread
static NSString *g_ready;      // where the new app waits. Main thread

static NSString *AppPath(void) { return g_exe[0] ? [@(g_exe) componentsSeparatedByString:@"/Contents/MacOS/"].firstObject : nil; }
static NSString *Version(NSString *app) { return [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]][@"CFBundleShortVersionString"]; }
static BOOL Newer(NSString *a, NSString *b) { return [a compare:b options:NSNumericSearch] == NSOrderedDescending; }

static BOOL Passes(NSString *app, NSString *rule) {
  SecStaticCodeRef code = NULL; SecRequirementRef must = NULL;
  BOOL ok = SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:app], kSecCSDefaultFlags, &code) == errSecSuccess
    && SecRequirementCreateWithString((__bridge CFStringRef)rule, kSecCSDefaultFlags, &must) == errSecSuccess
    && SecStaticCodeCheckValidity(code, kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode, must) == errSecSuccess;
  if (code) CFRelease(code);
  if (must) CFRelease(must);
  return ok;
}

// What a new version has to be signed like: by whoever signed this one. Nil when nobody did.
static NSString *Rule(void) {
  static NSString *rule; static dispatch_once_t once;
  dispatch_once(&once, ^{
    SecCodeRef me = NULL; SecStaticCodeRef code = NULL; CFDictionaryRef info = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &me) == errSecSuccess && SecCodeCopyStaticCode(me, kSecCSDefaultFlags, &code) == errSecSuccess)
      SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
    NSDictionary *d = CFBridgingRelease(info);
    NSString *team = d[(__bridge id)kSecCodeInfoTeamIdentifier], *name = d[(__bridge id)kSecCodeInfoIdentifier];
    if (code) CFRelease(code);
    if (me) CFRelease(me);
    if (!team.length || !name.length || !AppPath()) return;
    NSString *r = [NSString stringWithFormat:@"anchor apple generic and identifier \"%@\" and certificate leaf[subject.OU] = \"%@\"", name, team];
    // A release is only followed by a release, not by something signed while developing.
    NSString *release = [r stringByAppendingString:@" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"];
    rule = Passes(AppPath(), release) ? release : r;
  });
  return rule;
}

uint32_t bs_update_can(void) {
  if (!Rule()) return 1;
  return access(AppPath().stringByDeletingLastPathComponent.fileSystemRepresentation, W_OK) == 0 && access(AppPath().fileSystemRepresentation, W_OK) == 0 ? 0 : 2;
}

static void Say(NSString *state, NSString *version, NSString *error) {
  dispatch_async(dispatch_get_main_queue(), ^{ g_update = @{@"state": state, @"version": version ?: @"", @"error": error ?: @""}; });
}

static NSString *Staging(void) { return [AppPath().stringByDeletingLastPathComponent stringByAppendingPathComponent:@".BloodCap-update"]; }

// Unpacks and checks a download, off the main thread. Returns what is wrong with it.
static NSString *Unpack(NSURL *zip, NSString *version) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *dir = Staging(), *app = [dir stringByAppendingPathComponent:@"BloodCap.app"];
  [fm removeItemAtPath:dir error:nil];
  if (![fm createDirectoryAtPath:dir withIntermediateDirectories:NO attributes:nil error:nil]) return @"There is no room for the new version.";
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ditto"];
  t.arguments = @[@"-x", @"-k", zip.path, dir];
  t.standardError = NSFileHandle.fileHandleWithNullDevice;
  if (![t launchAndReturnError:nil]) return @"The download could not be opened.";
  [t waitUntilExit];
  if (t.terminationStatus || ![[fm attributesOfItemAtPath:app error:nil].fileType isEqual:NSFileTypeDirectory]) return @"The download could not be opened.";
  if (!Passes(app, Rule())) return @"The download is not signed by BloodCap's maker, so it was not installed.";
  // The signature covers the version, so an old release cannot pose as a new one.
  if (![Version(app) isEqual:version] || !Newer(version, Version(AppPath()))) return @"The download is not the version it should be.";
  return nil;
}

void bs_update_start(const uint8_t *feed, size_t n) {
  NSString *state = g_update[@"state"];
  if ([@[@"checking", @"downloading", @"ready"] containsObject:state ?: @""]) return;
  NSURL *url = [NSURL URLWithString:BSStr(feed, n)];
  NSString *mine = Version(AppPath());
  g_update = @{@"state": @"checking", @"version": @"", @"error": @""};
  if (!url || !mine || bs_update_can()) { g_update = @{@"state": @"failed", @"version": @"", @"error": @"This copy cannot update itself."}; return; }
  NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
  cfg.timeoutIntervalForRequest = 30;
  cfg.HTTPAdditionalHeaders = @{@"User-Agent": @"BloodCap"}; // nothing about the Mac or its user
  NSURLSession *net = [NSURLSession sessionWithConfiguration:cfg];
  [[net dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
    NSInteger code = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 200;
    if (code == 404) { Say(@"none", mine, nil); return; } // nothing is released yet
    id j = data && code == 200 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSString *tag = [j isKindOfClass:NSDictionary.class] ? j[@"tag_name"] : nil;
    if (![tag isKindOfClass:NSString.class]) { Say(@"failed", nil, @"Could not look for a new version."); return; }
    NSString *version = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
    if (!Newer(version, mine)) { Say(@"none", mine, nil); return; }
    NSURL *from = nil;
    if ([j[@"assets"] isKindOfClass:NSArray.class]) for (NSDictionary *a in j[@"assets"])
      if ([a isKindOfClass:NSDictionary.class] && [a[@"name"] isEqual:[NSString stringWithFormat:@"BloodCap-%@.zip", version]] && [a[@"browser_download_url"] isKindOfClass:NSString.class])
        from = [NSURL URLWithString:a[@"browser_download_url"]];
    if (!from || !([from.scheme isEqual:@"https"] || (from.fileURL && url.fileURL))) { Say(@"failed", version, @"The new version has no download yet."); return; }
    Say(@"downloading", version, nil);
    [[net downloadTaskWithURL:from completionHandler:^(NSURL *file, NSURLResponse *r2, NSError *e2) {
      NSInteger code2 = [r2 isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r2).statusCode : 200;
      NSString *bad = file && code2 == 200 ? Unpack(file, version) : @"The download broke off.";
      if (bad) { [NSFileManager.defaultManager removeItemAtPath:Staging() error:nil]; Say(@"failed", version, bad); return; }
      dispatch_async(dispatch_get_main_queue(), ^{ g_ready = [Staging() stringByAppendingPathComponent:@"BloodCap.app"]; });
      Say(@"ready", version, nil);
    }] resume];
    [net finishTasksAndInvalidate];
  }] resume];
}

size_t bs_update_state(uint8_t *out, size_t cap) { return BSOutJson(g_update ?: @{@"state": @"", @"version": @"", @"error": @""}, out, cap); }

int32_t bs_update_put(void) {
  if (!g_ready) return -1;
  // In one step: whoever looks finds the old version or the new one, never half of one.
  int bad = renamex_np(g_ready.fileSystemRepresentation, AppPath().fileSystemRepresentation, RENAME_SWAP);
  g_ready = nil;
  [NSFileManager.defaultManager removeItemAtPath:Staging() error:nil];
  g_update = bad ? @{@"state": @"failed", @"version": @"", @"error": @"The new version could not be put in place."} : nil;
  return bad ? -1 : 0;
}
