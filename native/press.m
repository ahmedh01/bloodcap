// The keys people press while recording, for showing on the video. Ordinary typing must never leave this
// file: `BSKeyName` turns it into nothing before anything is kept, logged or saved.
#import "common.h"
#include <Carbon/Carbon.h>

static CFMachPortRef g_tap; // main thread only, like the rest here
static CFRunLoopSourceRef g_source;
static pid_t g_only;        // the app whose window is recorded, 0 for a whole screen
static void (^g_heard)(NSString *, CMTime);

NSData *BSKeyLayout(void) {
  TISInputSourceRef s = TISCopyCurrentKeyboardLayoutInputSource();
  if (!s) return nil;
  NSData *d = [(__bridge NSData *)TISGetInputSourceProperty(s, kTISPropertyUnicodeKeyLayoutData) copy];
  CFRelease(s);
  return d;
}

// What is printed on the key, as it reads with Command held, so other alphabets show the letter macOS uses.
static NSString *Letter(uint16_t code, NSData *layout) {
  if (!layout.length) return nil;
  UInt32 dead = 0; UniCharCount n = 0; UniChar c[4];
  if (UCKeyTranslate(layout.bytes, code, kUCKeyActionDown, (cmdKey >> 8) & 0xff, LMGetKbdType(), kUCKeyTranslateNoDeadKeysMask, &dead, 4, &n, c) != noErr || !n) return nil;
  NSString *s = [NSString stringWithCharacters:c length:n];
  if ([s rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length || ![s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) return nil;
  return s.uppercaseString;
}

NSString *BSKeyName(uint16_t code, CGEventFlags f, NSData *layout) {
  BOOL ctrl = (f & kCGEventFlagMaskControl) != 0, opt = (f & kCGEventFlagMaskAlternate) != 0, shift = (f & kCGEventFlagMaskShift) != 0, cmd = (f & kCGEventFlagMaskCommand) != 0;
  if (ctrl && opt && cmd && !shift && (code == kVK_ANSI_P || code == kVK_ANSI_S || code == kVK_ANSI_R)) return nil; // our own, see keys.m
  // These type nothing, so they show on their own too.
  NSString *name = @{
    @(kVK_Return): @"Return", @(kVK_ANSI_KeypadEnter): @"Enter", @(kVK_Tab): @"Tab", @(kVK_Escape): @"Esc",
    @(kVK_LeftArrow): @"←", @(kVK_RightArrow): @"→", @(kVK_UpArrow): @"↑", @(kVK_DownArrow): @"↓",
    @(kVK_Home): @"Home", @(kVK_End): @"End", @(kVK_PageUp): @"Page Up", @(kVK_PageDown): @"Page Down",
    @(kVK_F1): @"F1", @(kVK_F2): @"F2", @(kVK_F3): @"F3", @(kVK_F4): @"F4", @(kVK_F5): @"F5", @(kVK_F6): @"F6",
    @(kVK_F7): @"F7", @(kVK_F8): @"F8", @(kVK_F9): @"F9", @(kVK_F10): @"F10", @(kVK_F11): @"F11", @(kVK_F12): @"F12"}[@(code)];
  if (!name) {
    // Anything else counts only with Command or Control. Option and Shift alone type characters, also in passwords.
    if (!cmd && !ctrl) return nil;
    name = code == kVK_Space ? @"Space" : code == kVK_Delete ? @"Delete" : code == kVK_ForwardDelete ? @"Forward Delete" : Letter(code, layout);
    if (!name) return nil;
  }
  return [NSString stringWithFormat:@"%@%@%@%@%@", ctrl ? @"⌃" : @"", opt ? @"⌥" : @"", shift ? @"⇧" : @"", cmd ? @"⌘" : @"", name];
}

static CGEventRef OnPress(CGEventTapProxy proxy, CGEventType type, CGEventRef e, void *ctx) {
  if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) { if (g_tap) CGEventTapEnable(g_tap, true); return e; }
  if (type != kCGEventKeyDown || !g_heard || CGEventGetIntegerValueField(e, kCGKeyboardEventAutorepeat)) return e;
  if (IsSecureEventInputEnabled()) return e; // a password field has the keyboard
  pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
  if (front == getpid() || (g_only && front != g_only)) return e; // that window is not in the picture
  CMTime now = CMClockGetTime(CMClockGetHostTimeClock());
  NSString *name = BSKeyName((uint16_t)CGEventGetIntegerValueField(e, kCGKeyboardEventKeycode), CGEventGetFlags(e), BSKeyLayout());
  if (name) g_heard(name, now);
  return e;
}

static void Unwatch(void) {
  if (g_source) { CFRunLoopRemoveSource(CFRunLoopGetMain(), g_source, kCFRunLoopCommonModes); CFRelease(g_source); g_source = NULL; }
  if (g_tap) { CFMachPortInvalidate(g_tap); CFRelease(g_tap); g_tap = NULL; }
  g_heard = nil;
}

void BSPressOff(void) { dispatch_async(dispatch_get_main_queue(), ^{ Unwatch(); }); }

void BSPressOn(pid_t only, void (^heard)(NSString *, CMTime)) {
  dispatch_async(dispatch_get_main_queue(), ^{
    Unwatch();
    if (!CGPreflightListenEventAccess()) return;
    g_tap = CGEventTapCreate(kCGSessionEventTap, kCGTailAppendEventTap, kCGEventTapOptionListenOnly, CGEventMaskBit(kCGEventKeyDown), OnPress, NULL);
    if (!g_tap) return;
    g_only = only; g_heard = heard;
    g_source = CFMachPortCreateRunLoopSource(NULL, g_tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), g_source, kCFRunLoopCommonModes);
  });
}
