// The menu bar icon. Blood says what is in the menu; choices are queued for it to collect.
#import "common.h"
#import <objc/runtime.h>
#include <os/lock.h>

enum { PickShow = 40, PickQuit = 41, PickUpdate = 43 }; // the same numbers as in app/menu.blood

static NSStatusItem *g_item;
static id g_awake;
static BOOL g_busy; // quitting now would lose something
static BOOL g_canLook; // for a new version; not while recording
static NSMutableArray<NSNumber *> *g_picks; // main thread only
static os_unfair_lock g_spotLock = OS_UNFAIR_LOCK_INIT;
static CGRect g_spot; // the icon, in points from the main display's top left

@interface BSMenuTarget : NSObject
@end
@implementation BSMenuTarget
- (void)pick:(NSMenuItem *)m {
  // Windows of an app hidden with Cmd-H do not show, the recording panel included.
  if (NSApp.hidden) [NSApp unhideWithoutActivation];
  [g_picks addObject:@(m.tag)];
}
- (BOOL)validateMenuItem:(NSMenuItem *)m { return m.tag != PickUpdate || g_canLook; }
@end
static BSMenuTarget *g_target;

// Blood's window layer reports Cmd-Q and closing the window as the same event, and only one of them should quit.
static void CatchQuitAndReopen(void) {
  static BOOL done;
  Class c = [(NSObject *)NSApp.delegate class];
  if (done || !c) return;
  done = YES;
  class_replaceMethod(c, @selector(cmdQuit:), imp_implementationWithBlock(^(id me, id sender) { [g_picks addObject:@(PickQuit)]; }), "v@:@");
  class_replaceMethod(c, @selector(applicationShouldTerminate:), imp_implementationWithBlock(^NSUInteger(id me, id app) {
    if (!g_busy) { // or a restart or log out would be called off
      bs_update_put(); // the loop does not get to it
      return NSTerminateNow;
    }
    [g_picks addObject:@(PickQuit)]; // the loop saves, then leaves
    return NSTerminateCancel;
  }), "Q@:@");
  class_replaceMethod(c, @selector(applicationShouldHandleReopen:hasVisibleWindows:), imp_implementationWithBlock(^BOOL(id me, id app, BOOL visible) {
    [g_picks addObject:@(PickShow)];
    return NO;
  }), "B@:@B");
}

// Blood's window layer makes the BloodCap menu, with the first window. Other apps have this at its top.
static void OfferUpdates(void) {
  NSMenu *menu = NSApp.mainMenu.itemArray.firstObject.submenu;
  if (!menu || [menu indexOfItemWithTag:PickUpdate] >= 0) return;
  NSMenuItem *m = [menu insertItemWithTitle:@"Check for Updates…" action:@selector(pick:) keyEquivalent:@"" atIndex:0];
  m.target = g_target;
  m.tag = PickUpdate;
  [menu insertItem:NSMenuItem.separatorItem atIndex:1];
}

void bs_menu_open(void) {
  if (g_item) return;
  g_picks = [NSMutableArray new];
  g_target = [BSMenuTarget new];
  g_item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
  g_item.autosaveName = @"BloodCap";
  // With no window open macOS would slow the app down, and agents and the shortcuts would wait.
  g_awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"Ready to record"];
}

static NSImage *Icon(NSString *state) {
  BOOL on = [state isEqual:@"recording"], paused = [state isEqual:@"paused"];
  NSString *says = on ? @"BloodCap, recording" : paused ? @"BloodCap, paused" : @"BloodCap";
  NSImage *i = [NSImage imageWithSystemSymbolName:paused ? @"drop.halffull" : @"drop.fill" accessibilityDescription:says];
  NSImageSymbolConfiguration *how = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightMedium];
  if (on || paused) how = [how configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.systemRedColor]]];
  i = [i imageWithSymbolConfiguration:how];
  i.template = !(on || paused);
  return i;
}

void bs_menu_set(const uint8_t *json, size_t n) {
  NSDictionary *d = BSJson(json, n);
  if (!g_item || !d) return;
  g_busy = [d[@"busy"] boolValue];
  g_canLook = NO;
  g_item.button.image = Icon(d[@"icon"]);
  NSMenu *menu = [NSMenu new];
  menu.autoenablesItems = NO;
  NSMutableDictionary<NSString *, NSMenu *> *subs = [NSMutableDictionary new];
  for (NSDictionary *x in d[@"items"]) {
    NSString *title = x[@"title"], *sub = x[@"sub"];
    NSMenu *into = menu;
    if (sub.length) {
      into = subs[sub];
      if (!into) {
        into = subs[sub] = [[NSMenu alloc] initWithTitle:sub];
        into.autoenablesItems = NO;
        [menu addItemWithTitle:sub action:nil keyEquivalent:@""].submenu = into;
      }
    }
    if (!title.length) { [into addItem:NSMenuItem.separatorItem]; continue; }
    NSInteger tag = [x[@"id"] integerValue];
    if (tag == PickUpdate) g_canLook = YES;
    if (!tag) { [into addItem:[NSMenuItem sectionHeaderWithTitle:title]]; continue; }
    NSMenuItem *m = [into addItemWithTitle:title action:@selector(pick:) keyEquivalent:@""];
    m.target = g_target;
    m.tag = tag;
    m.state = [x[@"on"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
  }
  g_item.menu = menu;
}

uint32_t bs_menu_next(void) {
  if (!g_item) return 0;
  CatchQuitAndReopen(); // the delegate comes with the first window
  OfferUpdates();
  BSPlaceWindow();
  NSRect r = g_item.button.window.frame;
  CGFloat top = NSMaxY(NSScreen.screens.firstObject.frame);
  os_unfair_lock_lock(&g_spotLock);
  g_spot = CGRectMake(r.origin.x, top - NSMaxY(r), r.size.width, r.size.height);
  os_unfair_lock_unlock(&g_spotLock);
  if (!g_picks.count) return 0;
  uint32_t k = g_picks[0].unsignedIntValue;
  [g_picks removeObjectAtIndex:0];
  return k;
}

BOOL BSOverMenuIcon(CGPoint p) {
  os_unfair_lock_lock(&g_spotLock);
  BOOL on = CGRectContainsPoint(g_spot, p);
  os_unfair_lock_unlock(&g_spotLock);
  return on;
}

uint32_t bs_screen_here(void) {
  for (NSScreen *s in NSScreen.screens)
    if (NSMouseInRect(NSEvent.mouseLocation, s.frame, NO)) return [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
  return CGMainDisplayID();
}

void bs_front(void) {
  [NSApp unhide:nil];
  for (NSWindow *w in NSApp.windows) {
    if (!w.canBecomeMainWindow || !(w.visible || w.miniaturized)) continue;
    [w deminiaturize:nil];
    [w makeKeyAndOrderFront:nil];
  }
  [NSApp activateIgnoringOtherApps:YES];
}
