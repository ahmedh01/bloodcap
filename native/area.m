// Choosing part of a screen by dragging, and the outline around it while it is recorded.
// Rectangles are in points from the top left of their display. Main thread only.
#import "common.h"

static const CGFloat kLeast = 80, kGrip = 5;
enum { EdgeL = 1, EdgeR = 2, EdgeT = 4, EdgeB = 8, Inside = 16 };

@interface BSAreaPanel : NSPanel
@end
@implementation BSAreaPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface BSAreaView : NSView
@end

static NSMutableArray<NSPanel *> *g_shades;
static __weak BSAreaView *g_on; // the screen that has the rectangle
static NSRect g_rect;
static CGFloat g_ratio; // width over height, 0 when free
static NSDictionary *g_answer;
static NSPanel *g_outline;
_Atomic long BSOutlineWindow;

static uint32_t DisplayOf(NSScreen *s) { return [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue]; }
static NSColor *Red(void) { return [NSColor colorWithSRGBRed:0.90 green:0.13 blue:0.20 alpha:1]; }

static NSPanel *Sheet(NSRect frame, NSInteger level) {
  NSPanel *p = [[BSAreaPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
  p.releasedWhenClosed = NO; p.opaque = NO; p.backgroundColor = NSColor.clearColor; p.hasShadow = NO;
  p.level = level; p.hidesOnDeactivate = NO; p.animationBehavior = NSWindowAnimationBehaviorNone;
  p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary;
  [p setFrame:frame display:NO];
  return p;
}

static void CloseShades(void) {
  for (NSPanel *p in g_shades) [p orderOut:nil];
  g_shades = nil; g_on = nil;
}

/// The rectangle from a fixed corner to the pointer, kept in shape and on the screen.
static NSRect Stretch(NSPoint from, NSPoint to, CGFloat ratio, NSSize room) {
  to.x = MIN(MAX(to.x, 0), room.width); to.y = MIN(MAX(to.y, 0), room.height);
  CGFloat w = fabs(to.x - from.x), h = fabs(to.y - from.y);
  if (ratio > 0) {
    CGFloat mostW = to.x < from.x ? from.x : room.width - from.x, mostH = to.y < from.y ? from.y : room.height - from.y;
    w = MIN(MAX(w, h * ratio), MIN(mostW, mostH * ratio));
    h = w / ratio;
  }
  return NSMakeRect(to.x < from.x ? from.x - w : from.x, to.y < from.y ? from.y - h : from.y, w, h);
}

@implementation BSAreaView {
  int _grab;
  NSPoint _from;
  NSRect _was;
  NSVisualEffectView *_bar;
  NSButton *_go;
  NSSegmentedControl *_shape;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (instancetype)initWithFrame:(NSRect)f {
  if (!(self = [super initWithFrame:f])) return nil;
  _shape = [NSSegmentedControl segmentedControlWithLabels:@[@"Free", @"16:9", @"9:16", @"1:1"] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(shape:)];
  NSButton *no = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
  _go = [NSButton buttonWithTitle:@"Record this area" target:self action:@selector(accept:)];
  _go.bezelColor = Red();
  for (NSView *b in @[_shape, no, _go]) [(NSControl *)b setRefusesFirstResponder:YES];
  NSStackView *row = [NSStackView stackViewWithViews:@[_shape, no, _go]];
  row.spacing = 10; row.edgeInsets = NSEdgeInsetsMake(10, 12, 10, 12);
  _bar = [NSVisualEffectView new];
  _bar.material = NSVisualEffectMaterialHUDWindow; _bar.state = NSVisualEffectStateActive;
  _bar.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  _bar.wantsLayer = YES; _bar.layer.cornerRadius = 10; _bar.layer.masksToBounds = YES;
  NSSize s = row.fittingSize;
  row.frame = NSMakeRect(0, 0, s.width, s.height); row.translatesAutoresizingMaskIntoConstraints = YES;
  _bar.frame = row.frame;
  [_bar addSubview:row]; [self addSubview:_bar];
  return self;
}

- (void)refresh {
  BOOL has = g_on == self && g_rect.size.width > 0;
  _go.enabled = has;
  _shape.selectedSegment = g_ratio == 0 ? 0 : g_ratio > 1 ? 1 : g_ratio < 1 ? 2 : 3;
  _bar.hidden = g_on != nil && (g_on != self || _grab != 0);
  NSSize b = _bar.frame.size, room = self.bounds.size;
  CGFloat x = (room.width - b.width) / 2, y = room.height * 0.6;
  if (has) { // under the area, else over it, else inside it
    x = MIN(MAX(NSMidX(g_rect) - b.width / 2, 12), room.width - b.width - 12);
    y = NSMaxY(g_rect) + 14;
    if (y + b.height > room.height - 12) y = NSMinY(g_rect) - 38 - b.height; // clear of the size label
    if (y < 44) y = NSMaxY(g_rect) - 14 - b.height;
  }
  [_bar setFrameOrigin:NSMakePoint(round(x), round(y))];
  self.needsDisplay = YES;
  [self.window invalidateCursorRectsForView:self];
}
static void RefreshAll(void) { for (NSPanel *p in g_shades) [(BSAreaView *)p.contentView refresh]; }

- (void)eachGrip:(void (^)(int edges, NSRect r))f {
  if (g_on != self || g_rect.size.width <= 0) return;
  for (int i = 0; i < 9; i++) {
    int cx = i % 3, cy = i / 3;
    if ((cx == 1 && cy == 1) || (g_ratio > 0 && (cx == 1 || cy == 1))) continue; // a locked shape only stretches by its corners
    CGFloat x = NSMinX(g_rect) + g_rect.size.width * cx / 2, y = NSMinY(g_rect) + g_rect.size.height * cy / 2;
    f((cx == 0 ? EdgeL : cx == 2 ? EdgeR : 0) | (cy == 0 ? EdgeT : cy == 2 ? EdgeB : 0), NSMakeRect(x - kGrip, y - kGrip, kGrip * 2, kGrip * 2));
  }
}

- (void)drawText:(NSString *)s size:(CGFloat)size centre:(NSPoint)c {
  NSDictionary *at = @{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightSemibold], NSForegroundColorAttributeName: NSColor.whiteColor};
  NSSize z = [s sizeWithAttributes:at];
  NSRect r = NSMakeRect(round(c.x - z.width / 2), round(c.y - z.height / 2), z.width, z.height);
  [[NSColor colorWithWhite:0 alpha:0.6] setFill];
  [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, -8, -4) xRadius:6 yRadius:6] fill];
  [s drawAtPoint:r.origin withAttributes:at];
}

- (void)drawRect:(NSRect)dirty {
  [[NSColor colorWithWhite:0 alpha:0.45] setFill];
  NSRectFill(self.bounds);
  if (g_on != self || g_rect.size.width <= 0) {
    if (!g_on) [self drawText:@"Drag a box around what you want to record" size:20 centre:NSMakePoint(NSMidX(self.bounds), self.bounds.size.height * 0.5)];
    return;
  }
  // Almost clear, not clear: macOS sends clicks on fully clear pixels to the window behind.
  [[NSColor colorWithWhite:0 alpha:0.01] setFill];
  NSRectFillUsingOperation(g_rect, NSCompositingOperationCopy);
  [Red() setStroke];
  NSBezierPath *line = [NSBezierPath bezierPathWithRect:NSInsetRect(g_rect, -1, -1)];
  line.lineWidth = 2; [line stroke];
  [self eachGrip:^(int e, NSRect r) {
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:r];
    [NSColor.whiteColor setFill]; [dot fill]; [dot stroke];
  }];
  CGFloat y = NSMinY(g_rect) > 34 ? NSMinY(g_rect) - 18 : NSMinY(g_rect) + 20;
  [self drawText:[NSString stringWithFormat:@"%.0f x %.0f", g_rect.size.width, g_rect.size.height] size:13 centre:NSMakePoint(MAX(NSMidX(g_rect), 60), y)];
}

- (void)resetCursorRects {
  [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor];
  if (g_on == self && g_rect.size.width > 0) [self addCursorRect:g_rect cursor:NSCursor.openHandCursor];
  if (!_bar.hidden) [self addCursorRect:_bar.frame cursor:NSCursor.arrowCursor];
}

- (void)mouseDown:(NSEvent *)e {
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  [self.window makeKeyWindow];
  __block int hit = 0;
  [self eachGrip:^(int edges, NSRect r) { if (NSPointInRect(p, NSInsetRect(r, -6, -6))) hit = edges; }];
  if (!hit && g_on == self && NSPointInRect(p, g_rect)) hit = Inside;
  if (!hit) { g_on = self; g_rect = (NSRect){p, NSZeroSize}; hit = EdgeR | EdgeB; }
  _grab = hit; _from = p; _was = g_rect;
  RefreshAll();
}

- (void)mouseDragged:(NSEvent *)e {
  if (!_grab) return;
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  NSSize room = self.bounds.size;
  if (_grab == Inside) {
    g_rect.origin.x = MIN(MAX(_was.origin.x + p.x - _from.x, 0), room.width - _was.size.width);
    g_rect.origin.y = MIN(MAX(_was.origin.y + p.y - _from.y, 0), room.height - _was.size.height);
  } else {
    NSPoint fixed = NSMakePoint(_grab & EdgeL ? NSMaxX(_was) : NSMinX(_was), _grab & EdgeT ? NSMaxY(_was) : NSMinY(_was));
    if (!(_grab & (EdgeL | EdgeR))) p.x = NSMaxX(_was);
    if (!(_grab & (EdgeT | EdgeB))) p.y = NSMaxY(_was);
    g_rect = Stretch(fixed, p, g_ratio, room);
  }
  RefreshAll();
}

- (void)mouseUp:(NSEvent *)e {
  if (!_grab) return;
  _grab = 0;
  if (g_rect.size.width < kLeast || g_rect.size.height < kLeast) { // a click, or too small to be meant
    if (_was.size.width > 0) g_rect = _was; else { g_rect = NSZeroRect; g_on = nil; }
  }
  RefreshAll();
}

- (void)shape:(NSSegmentedControl *)c {
  const CGFloat all[4] = {0, 16.0 / 9, 9.0 / 16, 1};
  g_ratio = all[c.selectedSegment];
  if (g_ratio > 0 && g_on == self) { // same middle, about the same size
    NSSize room = self.bounds.size;
    CGFloat w = sqrt(g_rect.size.width * g_rect.size.height * g_ratio);
    w = MIN(MAX(w, MAX(kLeast, kLeast * g_ratio)), MIN(room.width, room.height * g_ratio));
    CGFloat h = w / g_ratio;
    g_rect = NSMakeRect(MIN(MAX(NSMidX(g_rect) - w / 2, 0), room.width - w), MIN(MAX(NSMidY(g_rect) - h / 2, 0), room.height - h), w, h);
  }
  RefreshAll();
}

- (void)accept:(id)s {
  if (!g_on || g_rect.size.width <= 0) return;
  NSScreen *on = g_on.window.screen;
  if (!on) return;
  CGFloat x = round(g_rect.origin.x), y = round(g_rect.origin.y);
  CGFloat w = MIN(round(g_rect.size.width), on.frame.size.width - x), h = MIN(round(g_rect.size.height), on.frame.size.height - y);
  g_answer = @{@"display": @(DisplayOf(on)), @"x": @(x), @"y": @(y), @"w": @(w), @"h": @(h)};
  CloseShades();
}
- (void)cancel:(id)s { g_answer = @{@"display": @0, @"x": @0, @"y": @0, @"w": @0, @"h": @0}; CloseShades(); }
- (void)keyDown:(NSEvent *)e {
  if (e.keyCode == 53) [self cancel:nil];
  else if (e.keyCode == 36 || e.keyCode == 76) [self accept:nil];
}
@end

void bs_area_open(uint32_t display, double x, double y, double w, double h) {
  CloseShades();
  g_answer = nil; g_rect = NSZeroRect;
  g_shades = [NSMutableArray new];
  NSPanel *front = nil;
  for (NSScreen *s in NSScreen.screens) {
    NSPanel *p = Sheet(s.frame, NSStatusWindowLevel + 1);
    BSAreaView *v = [[BSAreaView alloc] initWithFrame:NSMakeRect(0, 0, s.frame.size.width, s.frame.size.height)];
    p.contentView = v;
    [g_shades addObject:p];
    // Start from the last area, if its screen is here and it still fits.
    if (DisplayOf(s) == display && w >= kLeast && h >= kLeast && x >= 0 && y >= 0 && x + w <= s.frame.size.width && y + h <= s.frame.size.height) {
      g_on = v; g_rect = NSMakeRect(x, y, w, h); front = p;
    }
    if (!front && NSPointInRect(NSEvent.mouseLocation, s.frame)) front = p;
  }
  if (g_rect.size.width > 0 && g_ratio > 0 && fabs(w / h / g_ratio - 1) > 0.02) g_ratio = 0;
  RefreshAll();
  for (NSPanel *p in g_shades) [p orderFrontRegardless];
  front = front ?: g_shades.firstObject;
  [front makeKeyAndOrderFront:nil];
  [front makeFirstResponder:front.contentView];
}

size_t bs_area_poll(uint8_t *out, size_t cap) {
  if (!g_answer) return 0;
  NSDictionary *a = g_answer; g_answer = nil;
  return BSOutJson(a, out, cap);
}

// ---- the outline while recording: clicks go through it, and it is left out of the picture ----

@interface BSOutlineView : NSView
@end
@implementation BSOutlineView
- (void)drawRect:(NSRect)r {
  [Red() setStroke];
  NSBezierPath *line = [NSBezierPath bezierPathWithRect:NSInsetRect(self.bounds, 1.5, 1.5)];
  line.lineWidth = 3; [line stroke];
}
@end

void bs_area_outline(uint32_t display, double x, double y, double w, double h) {
  [g_outline orderOut:nil]; g_outline = nil;
  if (w <= 0) return;
  for (NSScreen *s in NSScreen.screens) if (DisplayOf(s) == display) {
    NSRect r = NSMakeRect(NSMinX(s.frame) + x, NSMaxY(s.frame) - y - h, w, h);
    g_outline = Sheet(NSInsetRect(r, -3, -3), NSFloatingWindowLevel);
    g_outline.ignoresMouseEvents = YES;
    g_outline.contentView = [BSOutlineView new];
    [g_outline orderFrontRegardless];
  }
  BSOutlineWindow = g_outline.windowNumber;
}
