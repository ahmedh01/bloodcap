// One compositor for preview, stills and export. All motion arrives precomputed from Blood as a
// float table (BS_STRIDE floats per 1/60 s frame), so this file only draws.
#include <unistd.h>
#import "common.h"
#import <CoreText/CoreText.h>
#import <Metal/Metal.h>
#import <Speech/Speech.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

enum { F_X, F_Y, F_W, F_H, F_CX, F_CY, F_CALPHA, F_CLICK, F_ZOOM, F_CLIP, F_FULL, F_CAM, BS_STRIDE };
#define TABLE_FPS 60.0

static CGColorSpaceRef SRGB(void) { static CGColorSpaceRef c; static dispatch_once_t o; dispatch_once(&o, ^{ c = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); }); return c; }

static CIColor *Hex(NSString *h, CGFloat a) {
  unsigned v = 0; [[NSScanner scannerWithString:h ?: @"000000"] scanHexInt:&v];
  return [CIColor colorWithRed:((v >> 16) & 255) / 255.0 green:((v >> 8) & 255) / 255.0 blue:(v & 255) / 255.0 alpha:a colorSpace:SRGB()];
}

// ---- plan ----

@interface BSPlan : NSObject {
@public
  NSDictionary *json;
  NSArray *clips, *voices, *captions, *lines, *keys;
  NSData *table;
  size_t frames;
  CGSize size;
  CMPersistentTrackID screenTrack, camTrack;
  CIImage *background, *arrow, *ripple;
  NSCache *text;
}
@end
@implementation BSPlan
- (const float *)at:(double)t {
  if (!frames) return NULL;
  size_t i = (size_t)MAX(0, t * TABLE_FPS + 0.5);
  return (const float *)table.bytes + MIN(i, frames - 1) * BS_STRIDE;
}
@end

static CIImage *Draw(CGSize s, void (^body)(CGContextRef)) {
  CGContextRef g = CGBitmapContextCreate(NULL, (size_t)ceil(s.width), (size_t)ceil(s.height), 8, 0, SRGB(), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
  body(g);
  CGImageRef i = CGBitmapContextCreateImage(g);
  CIImage *c = [CIImage imageWithCGImage:i];
  CGImageRelease(i); CGContextRelease(g);
  return c;
}

static CGColorRef CG(NSString *hex, CGFloat a) CF_RETURNS_RETAINED {
  unsigned v = 0; [[NSScanner scannerWithString:hex ?: @"000000"] scanHexInt:&v];
  return CGColorCreateSRGB(((v >> 16) & 255) / 255.0, ((v >> 8) & 255) / 255.0, (v & 255) / 255.0, a);
}

static CIImage *Background(NSArray *c, CGSize s) {
  return Draw(s, ^(CGContextRef g) {
    void (^grad)(NSString *, CGFloat, NSString *, CGFloat, BOOL, CGPoint, CGFloat) = ^(NSString *h0, CGFloat a0, NSString *h1, CGFloat a1, BOOL radial, CGPoint p, CGFloat r) {
      CGColorRef k0 = CG(h0, a0), k1 = CG(h1, a1);
      CGGradientRef gr = CGGradientCreateWithColors(SRGB(), (__bridge CFArrayRef)@[(__bridge id)k0, (__bridge id)k1], NULL);
      if (radial) CGContextDrawRadialGradient(g, gr, p, 0, p, r, 0);
      else CGContextDrawLinearGradient(g, gr, CGPointMake(0, s.height), CGPointMake(s.width, 0), 3);
      CGGradientRelease(gr); CGColorRelease(k0); CGColorRelease(k1);
    };
    CGFloat m = MAX(s.width, s.height);
    grad(c[0], 1, c[1], 1, NO, CGPointZero, 0);
    if (c.count > 2) {
      grad(c[2], 0.85, c[2], 0, YES, CGPointMake(s.width * 0.86, s.height * 0.92), m * 0.55);
      grad(c[2], 0.45, c[2], 0, YES, CGPointMake(s.width * 0.08, s.height * 0.05), m * 0.42);
    }
  });
}

// The classic arrow, tip at the image's top left, 24 units tall, drawn at 256 px for crisp zooms.
static CIImage *Arrow(void) {
  return Draw(CGSizeMake(256, 320), ^(CGContextRef g) {
    CGContextTranslateCTM(g, 0, 320); CGContextScaleCTM(g, 12.5, -12.5); CGContextTranslateCTM(g, 1.5, 1.5);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPoint pts[] = {{0, 0}, {0, 16.6}, {3.9, 13.0}, {6.6, 19.3}, {9.5, 18.0}, {6.8, 11.9}, {12.1, 11.9}};
    CGPathAddLines(p, NULL, pts, 7); CGPathCloseSubpath(p);
    CGContextSetShadowWithColor(g, CGSizeMake(0, -10), 14, (__bridge CGColorRef)(id)[NSColor colorWithWhite:0 alpha:0.45].CGColor);
    CGContextSetLineJoin(g, kCGLineJoinRound); CGContextSetLineWidth(g, 2.2);
    CGContextSetRGBStrokeColor(g, 1, 1, 1, 1); CGContextAddPath(g, p); CGContextStrokePath(g);
    CGContextSetShadowWithColor(g, CGSizeZero, 0, NULL);
    CGContextSetRGBFillColor(g, 0.04, 0.03, 0.04, 1); CGContextAddPath(g, p); CGContextFillPath(g);
    CGPathRelease(p);
  });
}

static CIImage *Ripple(NSString *hex) {
  return Draw(CGSizeMake(256, 256), ^(CGContextRef g) {
    CGColorRef k = CG(hex, 1), f = CG(hex, 0.28);
    CGContextSetFillColorWithColor(g, f); CGContextFillEllipseInRect(g, CGRectMake(8, 8, 240, 240));
    CGContextSetStrokeColorWithColor(g, k); CGContextSetLineWidth(g, 12); CGContextStrokeEllipseInRect(g, CGRectMake(10, 10, 236, 236));
    CGColorRelease(k); CGColorRelease(f);
  });
}

static CIImage *Rounded(CGRect r, CGFloat radius, CIColor *c) {
  CIFilter *f = [CIFilter filterWithName:@"CIRoundedRectangleGenerator"];
  [f setValue:[CIVector vectorWithCGRect:r] forKey:@"inputExtent"];
  [f setValue:@(MAX(0, MIN(radius, MIN(r.size.width, r.size.height) / 2))) forKey:@"inputRadius"];
  [f setValue:c forKey:@"inputColor"];
  return f.outputImage;
}

static CIImage *Masked(CIImage *img, CIImage *mask) {
  CIFilter *f = [CIFilter filterWithName:@"CISourceInCompositing"];
  [f setValue:img forKey:kCIInputImageKey]; [f setValue:mask forKey:kCIInputBackgroundImageKey];
  return f.outputImage;
}

static CIImage *Faded(CIImage *img, CGFloat a) {
  if (a >= 0.999) return img;
  return [img imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{@"inputAVector": [CIVector vectorWithX:0 Y:0 Z:0 W:a],
    @"inputRVector": [CIVector vectorWithX:a Y:0 Z:0 W:0], @"inputGVector": [CIVector vectorWithX:0 Y:a Z:0 W:0], @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:a W:0]}];
}

static CIImage *FitInto(CIImage *img, CGRect to) {
  CGRect e = img.extent;
  CGAffineTransform m = CGAffineTransformMakeTranslation(to.origin.x, to.origin.y);
  m = CGAffineTransformScale(m, to.size.width / e.size.width, to.size.height / e.size.height);
  m = CGAffineTransformTranslate(m, -e.origin.x, -e.origin.y);
  return [img imageByApplyingTransform:m highQualityDownsample:YES];
}

static CIImage *Caption(BSPlan *p, NSDictionary *cap, NSInteger active) {
  NSString *key = [NSString stringWithFormat:@"%p/%ld", cap, (long)active];
  CIImage *hit = [p->text objectForKey:key];
  if (hit) return hit;
  CGFloat unit = MIN(p->size.width, p->size.height), pt = unit * [p->json[@"captionSize"] doubleValue];
  NSFont *font = [NSFont systemFontOfSize:pt weight:NSFontWeightHeavy];
  NSFontDescriptor *round = [font.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded];
  font = [NSFont fontWithDescriptor:round size:pt] ?: font;
  NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter;
  NSMutableAttributedString *s = [NSMutableAttributedString new];
  NSArray *words = cap[@"words"];
  unsigned hot = 0; [[NSScanner scannerWithString:p->json[@"accent"] ?: @"ff3b4e"] scanHexInt:&hot];
  NSColor *accent = [NSColor colorWithSRGBRed:((hot >> 16) & 255) / 255.0 green:((hot >> 8) & 255) / 255.0 blue:(hot & 255) / 255.0 alpha:1];
  for (NSUInteger i = 0; i < words.count; i++) {
    NSString *w = [words[i][@"text"] stringByAppendingString:i + 1 < words.count ? @" " : @""];
    [s appendAttributedString:[[NSAttributedString alloc] initWithString:w attributes:@{NSFontAttributeName: font, NSParagraphStyleAttributeName: ps,
      NSForegroundColorAttributeName: (NSInteger)i == active ? accent : NSColor.whiteColor}]];
  }
  CGFloat maxW = p->size.width * 0.82, padX = pt * 0.6, padY = pt * 0.34;
  CGRect b = [s boundingRectWithSize:NSMakeSize(maxW, 1e5) options:NSStringDrawingUsesLineFragmentOrigin];
  CGSize box = CGSizeMake(ceil(b.size.width + padX * 2), ceil(b.size.height + padY * 2));
  CIImage *img = Draw(box, ^(CGContextRef g) {
    NSGraphicsContext *old = NSGraphicsContext.currentContext;
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:g flipped:NO];
    [[NSColor colorWithSRGBRed:0.05 green:0.02 blue:0.025 alpha:0.78] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, box.width, box.height) xRadius:pt * 0.42 yRadius:pt * 0.42] fill];
    [s drawWithRect:NSMakeRect(padX, padY, ceil(b.size.width), b.size.height) options:NSStringDrawingUsesLineFragmentOrigin];
    NSGraphicsContext.currentContext = old;
  });
  [p->text setObject:img forKey:key];
  return img;
}

// Words with *these* in the accent colour. A title's first line is large, and what follows a | is small.
static NSAttributedString *Styled(BSPlan *p, NSString *text, CGFloat pt, NSFontWeight weight, CGFloat alpha) {
  NSFont *font = [NSFont systemFontOfSize:pt weight:weight];
  font = [NSFont fontWithDescriptor:[font.fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded] size:pt] ?: font;
  NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new]; ps.alignment = NSTextAlignmentCenter;
  unsigned hot = 0; [[NSScanner scannerWithString:p->json[@"accent"] ?: @"ff3b4e"] scanHexInt:&hot];
  NSColor *accent = [NSColor colorWithSRGBRed:((hot >> 16) & 255) / 255.0 green:((hot >> 8) & 255) / 255.0 blue:(hot & 255) / 255.0 alpha:1];
  NSMutableAttributedString *s = [NSMutableAttributedString new];
  NSArray *parts = [text componentsSeparatedByString:@"*"];
  for (NSUInteger i = 0; i < parts.count; i++) {
    BOOL marked = i % 2 && parts.count % 2; // an odd star is just a star
    NSString *part = parts.count % 2 || i == 0 ? parts[i] : [@"*" stringByAppendingString:parts[i]];
    [s appendAttributedString:[[NSAttributedString alloc] initWithString:part attributes:@{NSFontAttributeName: font, NSParagraphStyleAttributeName: ps,
      NSForegroundColorAttributeName: marked ? accent : [NSColor colorWithWhite:1 alpha:alpha]}]];
  }
  return s;
}

static CIImage *Words(BSPlan *p, NSDictionary *line, BOOL title) {
  NSString *key = [NSString stringWithFormat:@"line %p", line];
  CIImage *hit = [p->text objectForKey:key];
  if (hit) return hit;
  CGFloat unit = MIN(p->size.width, p->size.height), pt = unit * (title ? 0.1 : 0.054);
  NSMutableAttributedString *s = [NSMutableAttributedString new];
  if (title) {
    NSArray *rows = [line[@"text"] componentsSeparatedByString:@"|"];
    NSCharacterSet *sp = NSCharacterSet.whitespaceCharacterSet;
    for (NSUInteger i = 0; i < rows.count; i++) {
      if (i) [s appendAttributedString:Styled(p, @"\n", pt * 0.5, NSFontWeightMedium, 1)];
      [s appendAttributedString:Styled(p, [rows[i] stringByTrimmingCharactersInSet:sp], i ? pt * 0.5 : pt, i ? NSFontWeightMedium : NSFontWeightHeavy, i ? 0.82 : 1)];
    }
  } else [s appendAttributedString:Styled(p, line[@"text"], pt, NSFontWeightBold, 1)];
  CGFloat padX = title ? 0 : pt * 0.62, padY = title ? 0 : pt * 0.36;
  CGRect b = [s boundingRectWithSize:NSMakeSize(p->size.width * 0.88 - padX * 2, 1e5) options:NSStringDrawingUsesLineFragmentOrigin];
  CGSize box = CGSizeMake(ceil(b.size.width + padX * 2), ceil(b.size.height + padY * 2));
  CIImage *img = Draw(box, ^(CGContextRef g) {
    NSGraphicsContext *old = NSGraphicsContext.currentContext;
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:g flipped:NO];
    if (!title) {
      [[NSColor colorWithSRGBRed:0.07 green:0.015 blue:0.025 alpha:0.93] setFill];
      [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, box.width, box.height) xRadius:pt * 0.5 yRadius:pt * 0.5] fill];
    }
    [s drawWithRect:NSMakeRect(padX, padY, ceil(b.size.width), b.size.height) options:NSStringDrawingUsesLineFragmentOrigin];
    NSGraphicsContext.currentContext = old;
  });
  [p->text setObject:img forKey:key];
  return img;
}

static CIImage *Keycap(BSPlan *p, NSString *name) {
  NSString *key = [@"key " stringByAppendingString:name];
  CIImage *hit = [p->text objectForKey:key];
  if (hit) return hit;
  CGFloat pt = MIN(p->size.width, p->size.height) * [p->json[@"keysSize"] doubleValue], padX = pt * 0.6, padY = pt * 0.32, line = MAX(1, pt * 0.05);
  NSAttributedString *s = Styled(p, name, pt, NSFontWeightSemibold, 1);
  CGSize b = s.size, box = CGSizeMake(ceil(MAX(b.width + padX * 2, b.height + padY * 2)), ceil(b.height + padY * 2)); // at least square, like a key
  CIImage *img = Draw(box, ^(CGContextRef g) {
    NSGraphicsContext *old = NSGraphicsContext.currentContext;
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:g flipped:NO];
    NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(NSMakeRect(0, 0, box.width, box.height), line / 2, line / 2) xRadius:pt * 0.42 yRadius:pt * 0.42];
    [[NSColor colorWithSRGBRed:0.07 green:0.015 blue:0.025 alpha:0.93] setFill]; [edge fill];
    [[NSColor colorWithWhite:1 alpha:0.28] setStroke]; edge.lineWidth = line; [edge stroke];
    [s drawInRect:NSMakeRect(0, padY, box.width, b.height)];
    NSGraphicsContext.currentContext = old;
  });
  [p->text setObject:img forKey:key];
  return img;
}

static CIImage *Compose(BSPlan *p, double t, CVPixelBufferRef screen, CVPixelBufferRef cam) {
  CGSize S = p->size;
  CGFloat unit = MIN(S.width, S.height);
  CGRect canvas = CGRectMake(0, 0, S.width, S.height);
  CIImage *out = p->background;
  const float *f = [p at:t];
  if (!f || !p->clips.count) return out;
  NSDictionary *clip = p->clips[MIN((NSUInteger)MAX(0, f[F_CLIP]), p->clips.count - 1)];
  CGRect (^flip)(CGFloat, CGFloat, CGFloat, CGFloat) = ^(CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    return CGRectMake(x * S.width, S.height - (y + h) * S.height, w * S.width, h * S.height);
  };
  CGRect card = flip(f[F_X], f[F_Y], f[F_W], f[F_H]);
  CGFloat zoom = f[F_ZOOM], radius = [p->json[@"radius"] doubleValue] * unit * zoom;
  CGRect visible = card;
  NSArray *cl = clip[@"clip"]; // "fill" framing: the picture is larger than its window
  if (cl.count == 4) { visible = flip([cl[0] doubleValue], [cl[1] doubleValue], [cl[2] doubleValue], [cl[3] doubleValue]); radius = [p->json[@"radius"] doubleValue] * unit; }
  CGFloat full = cam && [clip[@"camera"] length] ? f[F_FULL] : 0, seen = cam && [clip[@"camera"] length] ? f[F_CAM] : 0; // how far the camera has grown, and how visible it is
  BOOL alone = full >= 1 && seen >= 1; // it covers everything else
  if (screen && !alone) {
    CGFloat shadow = [p->json[@"shadow"] doubleValue];
    if (shadow > 0.01) {
      CGFloat blur = unit * 0.035;
      CIImage *sh = Rounded(CGRectOffset(visible, 0, -unit * 0.014), radius, [CIColor colorWithRed:0 green:0 blue:0 alpha:shadow * 0.75]);
      sh = [[sh imageByApplyingGaussianBlurWithSigma:blur] imageByCroppingToRect:canvas];
      out = [sh imageByCompositingOverImage:out];
    }
    CIImage *src = [CIImage imageWithCVPixelBuffer:screen];
    NSArray *cr = clip[@"crop"]; // the part of the recording this clip keeps, from its top left
    if (cr.count == 4) {
      CGSize e = src.extent.size;
      CGFloat x = [cr[0] doubleValue], y = [cr[1] doubleValue], w = [cr[2] doubleValue], h = [cr[3] doubleValue];
      CGRect keep = CGRectMake(round(x * e.width), round((1 - y - h) * e.height), round(w * e.width), round(h * e.height));
      src = [src imageByCroppingToRect:CGRectIntersection(keep, src.extent)];
    }
    CIImage *img = [FitInto(src, card) imageByCroppingToRect:CGRectIntersection(visible, canvas)];
    if (radius > 0.5) img = Masked(img, Rounded(visible, radius, CIColor.whiteColor));
    out = [img imageByCompositingOverImage:out];
  }
  if (f[F_CALPHA] > 0.01 && !alone) {
    CGFloat px = f[F_CX] * S.width, py = S.height - f[F_CY] * S.height;
    CGFloat h = unit * 0.045 * [p->json[@"cursor"] doubleValue] * sqrt(zoom); // grows gently as the shot tightens
    if (f[F_CLICK] > 0.01) {
      CGFloat r = h * (0.5 + 1.1 * (1 - f[F_CLICK]));
      CIImage *rp = FitInto(p->ripple, CGRectMake(px - r, py - r, r * 2, r * 2));
      out = [Faded(rp, f[F_CLICK] * f[F_CALPHA]) imageByCompositingOverImage:out];
    }
    CGFloat press = 1 - 0.14 * f[F_CLICK], s = h * press;
    CIImage *ar = FitInto(p->arrow, CGRectMake(px - s * 0.075, py - s * 1.25 + s * 0.075, s, s * 1.25));
    out = [Faded(ar, f[F_CALPHA]) imageByCompositingOverImage:out];
  }
  CGRect taken[3]; int took = 0; BOOL covered = NO; // where the camera, words and captions are, for the keys to keep clear of
  NSDictionary *cj = p->json[@"camera"];
  if (seen > 0) {
    CIImage *ci = [CIImage imageWithCVPixelBuffer:cam];
    CGFloat side = unit * [cj[@"size"] doubleValue], m = unit * 0.045;
    NSInteger corner = [cj[@"corner"] integerValue]; // 0 bottom right, 1 bottom left, 2 top right, 3 top left
    CGRect r = CGRectMake(corner % 2 ? m : S.width - m - side, corner >= 2 ? S.height - m - side : m, side, side);
    if (full < 0.5) taken[took++] = r;
    r = CGRectMake(r.origin.x * (1 - full), r.origin.y * (1 - full), side + (S.width - side) * full, side + (S.height - side) * full);
    CGRect e = ci.extent; CGFloat q = MIN(e.size.width / r.size.width, e.size.height / r.size.height), w = r.size.width * q, h = r.size.height * q;
    ci = [ci imageByCroppingToRect:CGRectMake((e.size.width - w) / 2, (e.size.height - h) / 2, w, h)];
    ci = [ci imageByApplyingTransform:CGAffineTransformMake(-1, 0, 0, 1, e.size.width, 0)]; // mirrored, as people expect to see themselves
    ci = [FitInto(ci, r) imageByCroppingToRect:canvas];
    if (alone) out = ci;
    else {
      CGFloat now = MIN(r.size.width, r.size.height), rad = ([cj[@"round"] boolValue] ? now / 2 : now * 0.2) * (1 - full), bw = MAX(1, side * 0.018) * (1 - full);
      CIImage *sh = [Rounded(CGRectOffset(r, 0, -unit * 0.008), rad, [CIColor colorWithRed:0 green:0 blue:0 alpha:0.5]) imageByApplyingGaussianBlurWithSigma:unit * 0.016];
      CIImage *all = [Rounded(CGRectInset(r, -bw, -bw), rad + bw, [CIColor colorWithRed:1 green:1 blue:1 alpha:0.9]) imageByCompositingOverImage:[sh imageByCroppingToRect:canvas]];
      all = [Masked(ci, Rounded(r, rad, CIColor.whiteColor)) imageByCompositingOverImage:all];
      out = [Faded(all, seen) imageByCompositingOverImage:out];
    }
  }
  CGFloat low = 0; // how much of the bottom the words take, so captions go above them
  double total = p->frames / TABLE_FPS;
  for (NSDictionary *l in p->lines) {
    double t0 = [l[@"t0"] doubleValue], t1 = [l[@"t1"] doubleValue];
    if (t < t0 || t >= t1) continue;
    // Nothing fades at the very start or end of the movie: its first picture is what people see before it plays.
    double in = t0 < 0.05 ? 1 : MIN(1, (t - t0) / 0.28), gone = t1 > total - 0.05 ? 1 : MIN(1, (t1 - t) / 0.2);
    in = 1 - pow(1 - in, 3);
    CGFloat a = MIN(in, gone);
    BOOL title = [l[@"place"] isEqualToString:@"title"], top = [l[@"place"] isEqualToString:@"top"];
    CIImage *w = Words(p, l, title);
    CGFloat ww = w.extent.size.width, wh = w.extent.size.height, edge = S.height * (S.height > S.width ? 0.1 : 0.045);
    CGFloat y = title ? (S.height - wh) / 2 : top ? S.height - edge - wh : edge;
    if (title) covered = YES;
    else if (took < 2) taken[took++] = CGRectMake((S.width - ww) / 2, y, ww, wh);
    if (title) out = [Faded(p->background, a) imageByCompositingOverImage:out];
    y += (1 - in) * unit * (top ? 0.03 : -0.03); // slides in from its edge
    out = [Faded([w imageByApplyingTransform:CGAffineTransformMakeTranslation(round((S.width - ww) / 2), round(y))], a) imageByCompositingOverImage:out];
    if (!title && !top) low = edge + wh;
  }
  for (NSDictionary *cap in p->captions) {
    if (t < [cap[@"t0"] doubleValue] || t >= [cap[@"t1"] doubleValue]) continue;
    NSInteger active = -1; NSArray *w = cap[@"words"];
    for (NSUInteger i = 0; i < w.count; i++) if (t >= [w[i][@"t0"] doubleValue]) active = (NSInteger)i;
    CIImage *ci = Caption(p, cap, active);
    CGFloat y = MAX(S.height * (S.height > S.width ? 0.17 : 0.06), low ? low + unit * 0.02 : 0);
    if (took < 3) taken[took++] = CGRectMake((S.width - ci.extent.size.width) / 2, y, ci.extent.size.width, ci.extent.size.height);
    out = [[ci imageByApplyingTransform:CGAffineTransformMakeTranslation(round((S.width - ci.extent.size.width) / 2), round(y))] imageByCompositingOverImage:out];
    break;
  }
  for (NSUInteger i = 0; i < p->keys.count && !covered; i++) {
    NSDictionary *k = p->keys[i];
    double t0 = [k[@"t0"] doubleValue], t1 = [k[@"t1"] doubleValue];
    if (t < t0 || t >= t1) continue;
    // One key that takes over from another is simply there; only the first fades in and the last fades out.
    BOOL after = i > 0 && t0 - [p->keys[i - 1][@"t1"] doubleValue] < 0.001, before = i + 1 < p->keys.count && [p->keys[i + 1][@"t0"] doubleValue] - t1 < 0.001;
    CGFloat a = MIN(after ? 1 : MIN(1, (t - t0) / 0.1), before || t1 > total - 0.05 ? 1 : MIN(1, (t1 - t) / 0.2));
    CIImage *cap = Keycap(p, k[@"text"]);
    NSString *place = k[@"place"];
    BOOL top = [place hasPrefix:@"top"], left = [place hasSuffix:@"left"], right = [place hasSuffix:@"right"];
    CGFloat side = unit * 0.045, edge = S.height * (S.height > S.width ? 0.1 : 0.045), gap = unit * 0.02;
    CGRect r = {{0, 0}, cap.extent.size};
    r.origin.x = left ? side : right ? S.width - side - r.size.width : (S.width - r.size.width) / 2;
    r.origin.y = top ? S.height - edge - r.size.height : edge;
    for (int go = 0; go < took; go++) for (int j = 0; j < took; j++) // moving clear of one can run into another
      if (CGRectIntersectsRect(CGRectInset(taken[j], -gap / 2, -gap / 2), r)) r.origin.y = top ? CGRectGetMinY(taken[j]) - gap - r.size.height : CGRectGetMaxY(taken[j]) + gap;
    out = [Faded([cap imageByApplyingTransform:CGAffineTransformMakeTranslation(round(r.origin.x), round(r.origin.y))], a) imageByCompositingOverImage:out];
    break;
  }
  return [out imageByCroppingToRect:canvas];
}

// ---- AVFoundation compositor ----

@interface BSInstruction : NSObject <AVVideoCompositionInstruction> { @public BSPlan *plan; }
@property (nonatomic) CMTimeRange timeRange;
@property (nonatomic) BOOL enablePostProcessing, containsTweening;
@property (nonatomic, nullable) NSArray<NSValue *> *requiredSourceTrackIDs;
@property (nonatomic) CMPersistentTrackID passthroughTrackID;
@end
@implementation BSInstruction @end

@interface BSCompositor : NSObject <AVVideoCompositing> @end
@implementation BSCompositor { dispatch_queue_t _q; }
static CIContext *Gpu(void) {
  static CIContext *c; static dispatch_once_t o;
  dispatch_once(&o, ^{ c = [CIContext contextWithMTLDevice:MTLCreateSystemDefaultDevice() options:@{kCIContextWorkingColorSpace: (__bridge id)SRGB(), kCIContextCacheIntermediates: @NO}]; });
  return c;
}
- (instancetype)init { if ((self = [super init])) _q = dispatch_queue_create("studio.compositor", DISPATCH_QUEUE_SERIAL); return self; }
- (NSDictionary *)sourcePixelBufferAttributes { return @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferMetalCompatibilityKey: @YES}; }
- (NSDictionary *)requiredPixelBufferAttributesForRenderContext { return @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferMetalCompatibilityKey: @YES, (id)kCVPixelBufferIOSurfacePropertiesKey: @{}}; }
- (void)renderContextChanged:(AVVideoCompositionRenderContext *)c {}
- (void)startVideoCompositionRequest:(AVAsynchronousVideoCompositionRequest *)req {
  dispatch_async(_q, ^{ @autoreleasepool {
    BSPlan *p = ((BSInstruction *)req.videoCompositionInstruction)->plan;
    CVPixelBufferRef dst = [req.renderContext newPixelBuffer];
    if (!dst) { [req finishWithError:[NSError errorWithDomain:@"studio" code:1 userInfo:nil]]; return; }
    CVPixelBufferRef scr = [req sourceFrameByTrackID:p->screenTrack], cam = p->camTrack ? [req sourceFrameByTrackID:p->camTrack] : NULL;
    CIImage *img = Compose(p, CMTimeGetSeconds(req.compositionTime), scr, cam);
    [Gpu() render:img toCVPixelBuffer:dst bounds:CGRectMake(0, 0, p->size.width, p->size.height) colorSpace:SRGB()];
    [req finishWithComposedVideoFrame:dst];
    CVPixelBufferRelease(dst);
  } });
}
@end

// ---- building ----

static const double DUCK = 0.2, DUCK_DOWN = 0.25, DUCK_UP = 0.5; // how low it goes, and the seconds it takes
static CMTime T(double s) { return CMTimeMakeWithSeconds(s, 60000); }

static BSPlan *MakePlan(const uint8_t *json, size_t n, const float *fr, size_t count, uint32_t maxSide) {
  NSDictionary *j = BSJson(json, n);
  if (![j isKindOfClass:NSDictionary.class]) return nil;
  BSPlan *p = [BSPlan new];
  p->json = j; p->clips = j[@"clips"] ?: @[]; p->voices = j[@"voices"] ?: @[]; p->captions = j[@"captions"] ?: @[]; p->lines = j[@"lines"] ?: @[]; p->keys = j[@"keys"] ?: @[];
  p->table = [NSData dataWithBytes:fr length:count * sizeof(float)];
  p->frames = count / BS_STRIDE;
  CGFloat w = [j[@"w"] doubleValue], h = [j[@"h"] doubleValue];
  if (w < 16 || h < 16) return nil;
  CGFloat k = maxSide && MAX(w, h) > maxSide ? maxSide / MAX(w, h) : 1;
  p->size = CGSizeMake(round(w * k / 2) * 2, round(h * k / 2) * 2);
  p->background = Background(j[@"background"], p->size);
  p->arrow = Arrow(); p->ripple = Ripple(j[@"accent"]);
  p->text = [NSCache new];
  return p;
}

// Lays every clip end to end. Audio track i of each take lands on composition audio track i.
// How loud the video's own sound is at `t`, from 0 to 1: lower while a voice that asks for it speaks.
static double Ducked(NSArray *voices, double t) {
  double low = 1;
  for (NSDictionary *v in voices) {
    if (![v[@"duck"] boolValue]) continue;
    double a = [v[@"at"] doubleValue], b = a + [v[@"len"] doubleValue], away = t < a ? (a - t) / DUCK_DOWN : t > b ? (t - b) / DUCK_UP : 0;
    low = MIN(low, DUCK + (1 - DUCK) * MIN(1, away));
  }
  return low;
}

static AVMutableComposition *BuildMedia(BSPlan *p, AVMutableAudioMix **mixOut, NSString **err) {
  AVMutableComposition *c = [AVMutableComposition composition];
  AVMutableCompositionTrack *scr = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:1], *cam = nil;
  NSMutableArray<AVMutableCompositionTrack *> *aud = [NSMutableArray new];
  NSMutableArray<AVMutableAudioMixInputParameters *> *params = [NSMutableArray new];
  NSMutableDictionary<NSString *, AVURLAsset *> *assets = [NSMutableDictionary new];
  AVURLAsset *(^open)(NSString *) = ^(NSString *path) {
    AVURLAsset *a = assets[path];
    if (!a) assets[path] = a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
    return a;
  };
  CMTime at = kCMTimeZero;
  // Every second at which the way down or up for a voice begins or ends.
  NSMutableArray<NSNumber *> *bends = [NSMutableArray new];
  for (NSDictionary *v in p->voices) if ([v[@"duck"] boolValue]) {
    double a = [v[@"at"] doubleValue], b = a + [v[@"len"] doubleValue];
    [bends addObjectsFromArray:@[@(a - DUCK_DOWN), @(a), @(b), @(b + DUCK_UP)]];
  }
  [bends sortUsingSelector:@selector(compare:)];
  for (NSDictionary *cl in p->clips) {
    double in = [cl[@"start"] doubleValue], len = [cl[@"len"] doubleValue], speed = MAX(1e-6, [cl[@"speed"] doubleValue]), vol = [cl[@"volume"] doubleValue];
    CMTimeRange src = CMTimeRangeMake(T(in), T(len));
    CMTime outLen = T(len / speed);
    BOOL still = [cl[@"still"] boolValue]; // a sliver of the recording, stretched
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVURLAsset *a = open(cl[@"video"]);
    AVAssetTrack *v = [a tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!v) { *err = [NSString stringWithFormat:@"No video in %@", [cl[@"video"] lastPathComponent]]; return nil; }
    void (^put)(AVMutableCompositionTrack *, AVAssetTrack *) = ^(AVMutableCompositionTrack *dst, AVAssetTrack *from) {
      // A track can be a hair shorter than its movie, so take what exists and pad the rest.
      CMTime have = CMTimeRangeGetEnd(dst.timeRange);
      if (!dst.segments.count) have = kCMTimeZero;
      if (CMTimeCompare(have, at) < 0) [dst insertEmptyTimeRange:CMTimeRangeFromTimeToTime(have, at)];
      CMTimeRange r = CMTimeRangeGetIntersection(src, from.timeRange);
      if (still) {
        CMTime last = CMTimeSubtract(CMTimeRangeGetEnd(from.timeRange), src.duration); // there may be no picture at the very end
        r = CMTimeRangeMake(CMTimeMinimum(src.start, last), src.duration);
      }
      if (CMTIMERANGE_IS_EMPTY(r) || CMTIMERANGE_IS_INVALID(r)) return;
      [dst insertTimeRange:r ofTrack:from atTime:at error:nil];
      if (still) [dst scaleTimeRange:CMTimeRangeMake(at, r.duration) toDuration:outLen];
      else if (fabs(speed - 1) > 0.001) [dst scaleTimeRange:CMTimeRangeMake(at, r.duration) toDuration:T(CMTimeGetSeconds(r.duration) / speed)];
    };
    put(scr, v);
    NSString *camPath = cl[@"camera"];
    if (camPath.length) {
      AVAssetTrack *cv = [open(camPath) tracksWithMediaType:AVMediaTypeVideo].firstObject;
      if (cv) { if (!cam) cam = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:2]; put(cam, cv); }
    }
    NSUInteger i = 0;
    for (AVAssetTrack *at2 in still ? @[] : [a tracksWithMediaType:AVMediaTypeAudio]) {
      if (i == aud.count) {
        [aud addObject:[c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:(CMPersistentTrackID)(10 + i)]];
        [params addObject:[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:aud[i]]];
      }
      put(aud[i], at2);
      double from = CMTimeGetSeconds(at), end = from + len / speed;
      [params[i] setVolume:(float)(vol * Ducked(p->voices, from)) atTime:at];
      for (NSNumber *b in [bends arrayByAddingObject:@(end)]) {
        double to = MIN(b.doubleValue, end);
        if (to - from < 0.001) continue;
        double v0 = vol * Ducked(p->voices, from), v1 = vol * Ducked(p->voices, to);
        if (v0 != v1) [params[i] setVolumeRampFromStartVolume:(float)v0 toEndVolume:(float)v1 timeRange:CMTimeRangeFromTimeToTime(T(from), T(to))];
        from = to;
      }
      i++;
    }
#pragma clang diagnostic pop
    at = CMTimeAdd(at, outLen);
    for (AVMutableCompositionTrack *t in c.tracks) { // keep every track on the shared clock
      CMTime have = t.segments.count ? CMTimeRangeGetEnd(t.timeRange) : kCMTimeZero;
      if (t == scr && CMTimeCompare(have, at) < 0) [t insertEmptyTimeRange:CMTimeRangeFromTimeToTime(have, at)];
      if (CMTimeCompare(have, at) > 0) [t removeTimeRange:CMTimeRangeFromTimeToTime(at, have)];
    }
  }
  // Voices that overlap need a track each.
  NSMutableArray<AVMutableCompositionTrack *> *said = [NSMutableArray new];
  for (NSDictionary *v in p->voices) {
    AVAssetTrack *from = [open(v[@"file"]) tracksWithMediaType:AVMediaTypeAudio].firstObject;
    CMTime t0 = T([v[@"at"] doubleValue]);
    CMTimeRange r = CMTimeRangeGetIntersection(CMTimeRangeMake(T([v[@"start"] doubleValue]), T([v[@"len"] doubleValue])), from ? from.timeRange : kCMTimeRangeZero);
    if (CMTimeCompare(CMTimeAdd(t0, r.duration), at) > 0) r.duration = CMTimeSubtract(at, t0);
    if (CMTIMERANGE_IS_INVALID(r) || CMTimeCompare(r.duration, kCMTimeZero) <= 0) continue;
    NSUInteger i = 0;
    while (i < said.count && CMTimeCompare(CMTimeRangeGetEnd(said[i].timeRange), t0) > 0) i++;
    if (i == said.count) {
      [said addObject:[c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:(CMPersistentTrackID)(100 + i)]];
      [params addObject:[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:said[i]]];
    }
    CMTime have = said[i].segments.count ? CMTimeRangeGetEnd(said[i].timeRange) : kCMTimeZero;
    if (CMTimeCompare(have, t0) < 0) [said[i] insertEmptyTimeRange:CMTimeRangeFromTimeToTime(have, t0)];
    [said[i] insertTimeRange:r ofTrack:from atTime:t0 error:nil];
    [params[params.count - said.count + i] setVolume:[v[@"volume"] floatValue] atTime:t0];
  }
  p->screenTrack = 1; p->camTrack = cam ? 2 : 0;
  AVMutableAudioMix *mix = [AVMutableAudioMix audioMix]; mix.inputParameters = params; *mixOut = mix;
  return c;
}

static AVVideoComposition *BuildVideo(BSPlan *p, AVComposition *c, int fps) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  AVMutableVideoComposition *v = [AVMutableVideoComposition videoComposition];
  v.customVideoCompositorClass = BSCompositor.class;
  v.renderSize = p->size; v.frameDuration = CMTimeMake(1, fps);
  v.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2; v.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2; v.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2;
  BSInstruction *i = [BSInstruction new];
  i->plan = p; i.timeRange = CMTimeRangeMake(kCMTimeZero, c.duration); i.containsTweening = YES; i.passthroughTrackID = kCMPersistentTrackID_Invalid;
  i.requiredSourceTrackIDs = p->camTrack ? @[@(p->screenTrack), @(p->camTrack)] : @[@(p->screenTrack)];
  v.instructions = @[i];
  return v;
#pragma clang diagnostic pop
}

// ---- preview ----

static AVPlayer *g_player;
static AVPlayerItemVideoOutput *g_output;
static AVComposition *g_media;
static NSString *g_mediaKey;
static CVPixelBufferRef g_shown;
static CMPersistentTrackID g_cam;

int32_t bs_preview_load(const uint8_t *json, size_t n, const float *fr, size_t count, uint32_t maxSide) {
  @autoreleasepool {
    BSPlan *p = MakePlan(json, n, fr, count, maxSide);
    if (!p) return -1;
    if (!g_player) { g_player = [AVPlayer new]; g_player.actionAtItemEnd = AVPlayerActionAtItemEndPause; }
    if (!p->clips.count) { [g_player replaceCurrentItemWithPlayerItem:nil]; g_media = nil; g_mediaKey = nil; return 0; }
    NSString *key = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@[p->clips, p->voices] options:NSJSONWritingSortedKeys error:nil] encoding:NSUTF8StringEncoding];
    if (g_media && [key isEqualToString:g_mediaKey] && g_player.currentItem) { // only the look changed: keep playing
      p->screenTrack = 1; p->camTrack = g_cam;
      g_player.currentItem.videoComposition = BuildVideo(p, g_media, 60);
      return 0;
    }
    AVMutableAudioMix *mix = nil; NSString *err = nil;
    AVMutableComposition *c = BuildMedia(p, &mix, &err);
    if (!c) return -2;
    CMTime was = T(bs_preview_time());
    BOOL playing = g_player.rate > 0;
    AVPlayerItem *item = [AVPlayerItem playerItemWithAsset:c];
    item.videoComposition = BuildVideo(p, c, 60); item.audioMix = mix;
    item.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmSpectral;
    g_output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferMetalCompatibilityKey: @YES, (id)kCVPixelBufferIOSurfacePropertiesKey: @{}}];
    [item addOutput:g_output];
    [g_player replaceCurrentItemWithPlayerItem:item];
    [g_player seekToTime:CMTimeMinimum(was, c.duration) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    if (playing) [g_player play];
    g_media = c; g_mediaKey = key; g_cam = p->camTrack;
    return 0;
  }
}
void bs_preview_play(void) {
  if (!g_player.currentItem) return;
  if (CMTimeCompare(CMTimeAdd(g_player.currentTime, CMTimeMake(1, 20)), g_player.currentItem.duration) >= 0) [g_player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
  [g_player play];
}
void bs_preview_pause(void) { [g_player pause]; }
// Scrubbing asks for many seeks; run one at a time and jump to the newest.
static BOOL g_seeking; static double g_want = -1, g_goal = 0;
static void SeekNext(void) {
  if (g_seeking || g_want < 0 || !g_player.currentItem) return;
  double t = g_goal = g_want; g_want = -1; g_seeking = YES;
  [g_player seekToTime:T(t) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:^(BOOL ok) {
    dispatch_async(dispatch_get_main_queue(), ^{ g_seeking = NO; SeekNext(); });
  }];
}
// Lands on a whole frame. Between two frames the motion row could belong to the clip before the cut.
void bs_preview_seek(double t) {
  double len = g_player.currentItem ? CMTimeGetSeconds(g_player.currentItem.duration) : 0;
  double f = ceil(MAX(0, t) * 60 - 1e-6);
  if (isfinite(len) && len > 0) f = MIN(f, MAX(0, floor(len * 60) - 1));
  g_want = f / 60; SeekNext();
}
CMTimebaseRef BSPreviewClock(void) { return g_player.currentItem.timebase; }
void BSPreviewMute(BOOL on) { g_player.muted = on; }
// Until a seek lands the player says where it was, and one that was just given a new edit says 0.
double bs_preview_time(void) {
  if (g_want >= 0) return g_want;
  if (g_seeking && g_player.currentItem) return g_goal;
  double t = g_player.currentItem ? CMTimeGetSeconds(g_player.currentTime) : 0;
  return isfinite(t) ? MAX(0, t) : 0;
}
uint32_t bs_preview_playing(void) { return g_player.rate > 0 ? 1 : 0; }
uint64_t bs_preview_frame(void) {
  if (!g_output || !g_player.currentItem) return 0;
  CMTime t = [g_output itemTimeForHostTime:CACurrentMediaTime()];
  if (![g_output hasNewPixelBufferForItemTime:t]) return 0;
  CVPixelBufferRef px = [g_output copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
  if (!px) return 0;
  if (g_shown) CVPixelBufferRelease(g_shown);
  g_shown = px;
  return (uint64_t)(uintptr_t)px;
}

// ---- export and stills ----

// Exports wait in a queue and run one after another, so several shapes never fight over the encoder.
// The next one starts from the last one's callback, off the main thread, so all of this is locked.
@interface BSJob : NSObject { @public BSPlan *plan; NSURL *url; } @end
@implementation BSJob @end
static AVAssetExportSession *g_export;
static NSString *g_exportErr = @"";
static NSMutableArray<BSJob *> *g_jobs;
static size_t g_exportDone = 0;
static int g_exportState = 0; // 0 idle, 1 running, 2 done, 3 failed
static NSObject *ExportLock(void) { static NSObject *o; static dispatch_once_t once; dispatch_once(&once, ^{ o = [NSObject new]; }); return o; }

int32_t bs_export_add(const uint8_t *json, size_t n, const float *fr, size_t count, const uint8_t *out, size_t outN, uint32_t first) {
  @autoreleasepool {
    @synchronized (ExportLock()) {
      if (g_exportState == 1) return -3;
      if (first || !g_jobs) g_jobs = [NSMutableArray new];
      BSJob *job = [BSJob new];
      job->plan = MakePlan(json, n, fr, count, 0); job->url = [NSURL fileURLWithPath:BSStr(out, outN)];
      if (!job->plan || !job->plan->clips.count) return -1;
      [g_jobs addObject:job];
      return 0;
    }
  }
}
// Call with the lock held.
static BOOL NextExport(void) {
  BSJob *job = g_jobs[g_exportDone];
  BSPlan *p = job->plan;
  AVMutableAudioMix *mix = nil; NSString *err = nil;
  AVMutableComposition *c = BuildMedia(p, &mix, &err);
  if (!c) { g_exportErr = err; return NO; }
  [NSFileManager.defaultManager createDirectoryAtURL:job->url.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [NSFileManager.defaultManager removeItemAtURL:job->url error:nil];
  AVAssetExportSession *x = [AVAssetExportSession exportSessionWithAsset:c presetName:AVAssetExportPresetHighestQuality];
  int fps = [p->json[@"fps"] intValue] ?: 60;
  x.videoComposition = BuildVideo(p, c, fps); x.audioMix = mix; x.shouldOptimizeForNetworkUse = YES;
  x.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmSpectral;
  g_export = x;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  x.outputURL = job->url; x.outputFileType = AVFileTypeMPEG4;
  [x exportAsynchronouslyWithCompletionHandler:^{
    @autoreleasepool {
      @synchronized (ExportLock()) {
        if (x.status == AVAssetExportSessionStatusCompleted) {
          g_exportDone++;
          if (g_exportDone == g_jobs.count) g_exportState = 2;
          else if (!NextExport()) g_exportState = 3;
        } else {
          g_exportErr = x.status == AVAssetExportSessionStatusCancelled ? @"Export cancelled" : x.error.localizedDescription ?: @"Export failed";
          g_exportState = 3;
        }
        if (g_exportState != 1) { g_export = nil; g_jobs = nil; }
      }
    }
  }];
#pragma clang diagnostic pop
  return YES;
}
int32_t bs_export_go(void) {
  @autoreleasepool {
    @synchronized (ExportLock()) {
      if (g_exportState == 1) return -3;
      if (!g_jobs.count) return -1;
      g_exportDone = 0; g_exportErr = @"";
      if (!NextExport()) { g_exportState = 3; g_jobs = nil; return -2; }
      g_exportState = 1;
      return 0;
    }
  }
}
double bs_export_progress(void) {
  @synchronized (ExportLock()) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    switch (g_exportState) { case 1: return MIN(0.999, (g_exportDone + g_export.progress) / g_jobs.count); case 2: return 2; case 3: return -1; default: return -2; }
#pragma clang diagnostic pop
  }
}
size_t bs_export_done(void) { @synchronized (ExportLock()) { return g_exportDone; } }
size_t bs_export_error(uint8_t *out, size_t cap) { @synchronized (ExportLock()) { return BSOut(g_exportErr ?: @"", out, cap); } }
void bs_export_cancel(void) {
  @synchronized (ExportLock()) {
    if (g_exportState != 1) return;
    g_exportErr = @"Export cancelled";
    [g_jobs removeObjectsInRange:NSMakeRange(g_exportDone + 1, g_jobs.count - g_exportDone - 1)];
    [g_export cancelExport];
  }
}

int32_t bs_still(const uint8_t *json, size_t n, const float *fr, size_t count, double t, uint32_t maxSide, const uint8_t *out, size_t outN) {
  @autoreleasepool {
    BSPlan *p = MakePlan(json, n, fr, count, maxSide);
    if (!p || !p->clips.count) return -1;
    AVMutableAudioMix *mix = nil; NSString *err = nil;
    AVMutableComposition *c = BuildMedia(p, &mix, &err);
    if (!c) return -2;
    AVAssetImageGenerator *g = [AVAssetImageGenerator assetImageGeneratorWithAsset:c];
    g.videoComposition = BuildVideo(p, c, 60);
    g.requestedTimeToleranceBefore = g.requestedTimeToleranceAfter = kCMTimeZero;
    __block int32_t rc = -3;
    NSString *path = BSStr(out, outN);
    dispatch_semaphore_t s = dispatch_semaphore_create(0);
    CMTime at = CMTimeMinimum(T(MAX(0, t)), CMTimeSubtract(c.duration, CMTimeMake(1, 60)));
    [g generateCGImageAsynchronouslyForTime:at completionHandler:^(CGImageRef img, CMTime actual, NSError *e) {
      if (img) {
        NSData *png = [[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        if ([png writeToFile:path atomically:YES]) rc = 0;
      } else NSLog(@"still: %@", e);
      dispatch_semaphore_signal(s);
    }];
    dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
    return rc;
  }
}

// Compared small and in grey, each picture against the last one that counted as new. A few pixels are not
// enough: a blinking text cursor must not look like something happening.
size_t bs_changes(const uint8_t *path, size_t n, double *out, size_t cap) {
  @autoreleasepool {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:BSStr(path, n)] options:nil];
    AVAssetTrack *v = [a tracksWithMediaType:AVMediaTypeVideo].firstObject;
    CGSize s = v.naturalSize;
#pragma clang diagnostic pop
    AVAssetReader *r = v && s.width >= 1 ? [AVAssetReader assetReaderWithAsset:a error:nil] : nil;
    if (!r) return 0;
    size_t w = 480, h = MAX(16, (size_t)(480 * s.height / s.width) / 2 * 2);
    AVAssetReaderTrackOutput *o = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:v outputSettings:@{
      (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), (id)kCVPixelBufferWidthKey: @(w), (id)kCVPixelBufferHeightKey: @(h)}];
    o.alwaysCopiesSampleData = NO;
    [r addOutput:o];
    if (![r startReading]) return 0;
    NSMutableData *last = [NSMutableData dataWithLength:w * h];
    uint8_t *was = last.mutableBytes;
    size_t count = 0;
    for (CMSampleBufferRef sb; (sb = [o copyNextSampleBuffer]);) {
      CVPixelBufferRef px = CMSampleBufferGetImageBuffer(sb);
      double t = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb));
      if (px && isfinite(t)) {
        CVPixelBufferLockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
        const uint8_t *now = CVPixelBufferGetBaseAddressOfPlane(px, 0);
        size_t row = CVPixelBufferGetBytesPerRowOfPlane(px, 0), differ = 0;
        size_t pw = MIN(w, CVPixelBufferGetWidthOfPlane(px, 0)), ph = MIN(h, CVPixelBufferGetHeightOfPlane(px, 0));
        for (size_t y = 0; y < ph; y++) for (size_t x = 0; x < pw; x++) differ += abs((int)now[y * row + x] - was[y * w + x]) > 10;
        if (count == 0 || differ >= 12) {
          for (size_t y = 0; y < ph; y++) memcpy(was + y * w, now + y * row, pw);
          if (count < cap) out[count] = t;
          count++;
        }
        CVPixelBufferUnlockBaseAddress(px, kCVPixelBufferLock_ReadOnly);
      }
      CFRelease(sb);
    }
    return count;
  }
}

size_t bs_probe(const uint8_t *path, size_t n, uint8_t *out, size_t cap) {
  @autoreleasepool {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:BSStr(path, n)] options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
    AVAssetTrack *v = [a tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!v) return 0;
    CGSize s = CGSizeApplyAffineTransform(v.naturalSize, v.preferredTransform);
    return BSOutJson(@{@"duration": @(CMTimeGetSeconds(v.timeRange.duration)), @"width": @((int)fabs(s.width)), @"height": @((int)fabs(s.height)),
                       @"audio_tracks": @([a tracksWithMediaType:AVMediaTypeAudio].count)}, out, cap);
#pragma clang diagnostic pop
  }
}

// ---- speech to text, on this Mac only ----

static NSObject *g_sttLock; static NSDictionary *g_sttResult; static BOOL g_sttBusy; static SFSpeechRecognitionTask *g_sttTask;
static void SttDone(NSDictionary *d) { @synchronized(g_sttLock) { if (!g_sttResult) g_sttResult = d; } }

static NSMutableData *g_sttSound; // written before SttRun starts, read after it is done

/// The same file the recogniser hears, so times agree.
static void SttKeepSound(NSURL *audio) {
  NSMutableData *d = [NSMutableData new];
  AVAudioFile *f = [[AVAudioFile alloc] initForReading:audio error:nil];
  AVAudioFormat *to = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:8000 channels:1 interleaved:NO];
  AVAudioConverter *c = f ? [[AVAudioConverter alloc] initFromFormat:f.processingFormat toFormat:to] : nil;
  AVAudioPCMBuffer *in = c ? [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:16384] : nil;
  AVAudioPCMBuffer *out = c ? [[AVAudioPCMBuffer alloc] initWithPCMFormat:to frameCapacity:16384] : nil;
  while (c) {
    AVAudioConverterOutputStatus s = [c convertToBuffer:out error:nil withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount n, AVAudioConverterInputStatus *st) {
      if (f.framePosition >= f.length || ![f readIntoBuffer:in error:nil] || !in.frameLength) { *st = AVAudioConverterInputStatus_EndOfStream; return nil; }
      *st = AVAudioConverterInputStatus_HaveData; return in;
    }];
    if (out.frameLength) [d appendBytes:out.floatChannelData[0] length:out.frameLength * sizeof(float)];
    if (s != AVAudioConverterOutputStatus_HaveData) break;
  }
  g_sttSound = d;
}
size_t bs_transcribe_sound(size_t from, float *out, size_t cap) {
  size_t have = g_sttSound.length / sizeof(float);
  if (from >= have) { g_sttSound = nil; return 0; }
  size_t n = MIN(cap, have - from);
  memcpy(out, (const float *)g_sttSound.bytes + from, n * sizeof(float));
  return n;
}

static void SttRun(NSURL *audio) {
  SFSpeechRecognizer *r = [SFSpeechRecognizer new];
  if (!r.supportsOnDeviceRecognition) { SttDone(@{@"error": @"On-device speech recognition is not available for your language. Turn on Dictation in System Settings to download it."}); return; }
  SFSpeechURLRecognitionRequest *q = [[SFSpeechURLRecognitionRequest alloc] initWithURL:audio];
  q.requiresOnDeviceRecognition = YES; q.shouldReportPartialResults = YES; q.addsPunctuation = YES;
  NSMutableDictionary<NSNumber *, NSDictionary *> *words = [NSMutableDictionary new]; // keyed by start time: long audio arrives as several utterances
  g_sttTask = [r recognitionTaskWithRequest:q resultHandler:^(SFSpeechRecognitionResult *res, NSError *e) {
    if (res && (res.isFinal || res.speechRecognitionMetadata)) {
      for (SFTranscriptionSegment *s in res.bestTranscription.segments)
        words[@((NSInteger)(s.timestamp * 100))] = @{@"t0": @(s.timestamp), @"t1": @(s.timestamp + s.duration), @"text": s.substring};
    }
    if (res.isFinal || e) {
      [NSFileManager.defaultManager removeItemAtURL:audio error:nil]; // the voice copy never outlives the job
      if (!words.count && e) { SttDone(@{@"error": e.localizedDescription}); return; }
      NSArray *keys = [words.allKeys sortedArrayUsingSelector:@selector(compare:)];
      SttDone(@{@"words": [words objectsForKeys:keys notFoundMarker:@{}]});
    }
  }];
}

int32_t bs_transcribe_start(const uint8_t *path, size_t n) {
  static dispatch_once_t o; dispatch_once(&o, ^{ g_sttLock = [NSObject new]; });
  if (g_sttBusy) return -1;
  if (![NSBundle.mainBundle objectForInfoDictionaryKey:@"NSSpeechRecognitionUsageDescription"]) return -2; // macOS would kill an unbundled process
  if (getppid() != 1) return -2; // started from a shell, macOS checks the shell's privacy text and kills us
  g_sttBusy = YES; @synchronized(g_sttLock) { g_sttResult = nil; }
  NSURL *src = [NSURL fileURLWithPath:BSStr(path, n)];
  [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus st) {
    if (st != SFSpeechRecognizerAuthorizationStatusAuthorized) { SttDone(@{@"error": @"Speech Recognition permission is off. Turn it on in System Settings, Privacy & Security."}); return; }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVURLAsset *a = [AVURLAsset assetWithURL:src];
    AVAssetTrack *mic = [a tracksWithMediaType:AVMediaTypeAudio].lastObject; // the microphone is always the last track
    if (!mic) { SttDone(@{@"error": @"This take has no audio."}); return; }
    AVMutableComposition *c = [AVMutableComposition composition];
    [[c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:1] insertTimeRange:mic.timeRange ofTrack:mic atTime:mic.timeRange.start error:nil];
    NSURL *tmp = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".m4a"]]];
    AVAssetExportSession *x = [AVAssetExportSession exportSessionWithAsset:c presetName:AVAssetExportPresetAppleM4A];
    x.outputURL = tmp; x.outputFileType = AVFileTypeAppleM4A;
    [x exportAsynchronouslyWithCompletionHandler:^{
      if (x.status != AVAssetExportSessionStatusCompleted) { SttDone(@{@"error": x.error.localizedDescription ?: @"Could not read the audio."}); return; }
      SttKeepSound(tmp);
      dispatch_async(dispatch_get_main_queue(), ^{ SttRun(tmp); });
    }];
#pragma clang diagnostic pop
  }];
  return 0;
}
size_t bs_transcribe_poll(uint8_t *out, size_t cap) {
  if (!g_sttBusy) return 0;
  NSDictionary *r; @synchronized(g_sttLock) { r = g_sttResult; }
  if (!r) return 0;
  g_sttBusy = NO; g_sttTask = nil;
  return BSOutJson(r, out, cap);
}

// ---- desktop helpers ----

size_t bs_pick_video(uint8_t *out, size_t cap) {
  NSOpenPanel *p = [NSOpenPanel openPanel];
  p.allowedContentTypes = @[UTTypeMovie]; p.prompt = @"Add to timeline";
  return [p runModal] == NSModalResponseOK && p.URL ? BSOut(p.URL.path, out, cap) : 0;
}
void bs_reveal(const uint8_t *paths, size_t n) {
  NSMutableArray<NSURL *> *all = [NSMutableArray new];
  for (NSString *p in [BSStr(paths, n) componentsSeparatedByString:@"\n"]) if (p.length) [all addObject:[NSURL fileURLWithPath:p]];
  if (all.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:all];
}
int32_t bs_trash(const uint8_t *path, size_t n) {
  @autoreleasepool {
    NSURL *u = [NSURL fileURLWithPath:BSStr(path, n)];
    const char *instead = getenv("BLOODCAP_TRASH");
    if (instead) {
      NSString *to = [@(instead) stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingFormat:@"-%@", u.lastPathComponent]];
      return [NSFileManager.defaultManager moveItemAtURL:u toURL:[NSURL fileURLWithPath:to] error:nil] ? 0 : -1;
    }
    return [NSFileManager.defaultManager trashItemAtURL:u resultingItemURL:nil error:nil] ? 0 : -1;
  }
}
uint64_t bs_folder_bytes(const uint8_t *path, size_t n) {
  @autoreleasepool {
    uint64_t sum = 0;
    for (NSURL *u in [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:BSStr(path, n)] includingPropertiesForKeys:@[NSURLFileSizeKey] options:0 errorHandler:nil]) {
      NSNumber *size;
      if ([u getResourceValue:&size forKey:NSURLFileSizeKey error:nil]) sum += size.unsignedLongLongValue;
    }
    return sum;
  }
}
int32_t bs_png(const uint8_t *px, size_t n, uint32_t w, uint32_t h, const uint8_t *out, size_t outN) {
  if (n < (size_t)w * h * 4 || !w || !h) return -1;
  @autoreleasepool {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate((void *)px, w, h, 8, (size_t)w * 4, cs, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGImageRef img = CGBitmapContextCreateImage(c);
    NSData *d = [[[NSBitmapImageRep alloc] initWithCGImage:img] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    CGImageRelease(img); CGContextRelease(c); CGColorSpaceRelease(cs);
    return [d writeToFile:BSStr(out, outN) atomically:YES] ? 0 : -2;
  }
}
void bs_pump(double seconds) { @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false); } }

// ---- the floating recording panel: opens at the right edge, goes where it is dragged, stays there ----

static NSString *const kPanelSpot = @"recordingPanelOrigin";
static const CGFloat kPanelGap = 12;
static NSPoint g_grabMouse, g_grabOrigin;

static NSWindow *Panel(void) {
  for (NSWindow *w in NSApp.windows) if ([w isKindOfClass:NSPanel.class] && w.visible && [w.title hasSuffix:@"recording"]) return w;
  return nil;
}
static NSScreen *ScreenAt(NSPoint p) {
  for (NSScreen *s in NSScreen.screens) if (NSPointInRect(p, s.frame)) return s;
  return NSScreen.mainScreen;
}
/// Keeps the panel fully on its screen, and tidy against a side it was dropped close to.
static NSPoint Settle(NSRect f) {
  NSRect v = ScreenAt(NSMakePoint(NSMidX(f), NSMidY(f))).visibleFrame;
  CGFloat left = NSMinX(v) + kPanelGap, right = NSMaxX(v) - f.size.width - kPanelGap;
  CGFloat x = f.origin.x < left + 40 ? left : f.origin.x > right - 40 ? right : f.origin.x;
  CGFloat y = MIN(MAX(f.origin.y, NSMinY(v) + kPanelGap), NSMaxY(v) - f.size.height - kPanelGap);
  return NSMakePoint(round(x), round(y));
}
static NSPoint PanelSpot(double w, double h) {
  NSString *kept = [NSUserDefaults.standardUserDefaults stringForKey:kPanelSpot];
  if (kept) {
    NSRect f = {NSPointFromString(kept), {w, h}};
    for (NSScreen *s in NSScreen.screens) if (NSPointInRect(NSMakePoint(NSMidX(f), NSMidY(f)), s.frame)) return Settle(f);
  }
  NSRect v = ScreenAt(NSEvent.mouseLocation).visibleFrame;
  return NSMakePoint(NSMaxX(v) - w - kPanelGap, round(NSMidY(v) - h / 2));
}
double bs_panel_x(double w, double h) { return PanelSpot(w, h).x; }
double bs_panel_y(double w, double h) { return PanelSpot(w, h).y; }
static NSPoint Beside(double w, double h) {
  NSWindow *p = Panel();
  NSRect f = p ? p.frame : (NSRect){PanelSpot(60, 366), {60, 366}};
  NSRect v = ScreenAt(NSMakePoint(NSMidX(f), NSMidY(f))).visibleFrame;
  CGFloat x = NSMinX(f) - kPanelGap - w;
  if (x < NSMinX(v) + kPanelGap) x = NSMaxX(f) + kPanelGap;
  CGFloat y = MIN(MAX(NSMidY(f) - h / 2, NSMinY(v) + kPanelGap), NSMaxY(v) - h - kPanelGap);
  return NSMakePoint(round(x), round(y));
}
double bs_beside_x(double w, double h) { return Beside(w, h).x; }
double bs_beside_y(double w, double h) { return Beside(w, h).y; }
double bs_beside_low(double w, double h) {
  NSWindow *p = Panel();
  return p ? MAX(NSMinY(p.frame), NSMinY(ScreenAt(NSMakePoint(NSMidX(p.frame), NSMidY(p.frame))).visibleFrame) + kPanelGap) : Beside(w, h).y;
}
void bs_panel_grab(void) { g_grabMouse = NSEvent.mouseLocation; g_grabOrigin = Panel().frame.origin; }
uint32_t bs_panel_drag(void) {
  NSWindow *p = Panel();
  if (!p) return 0;
  NSPoint m = NSEvent.mouseLocation;
  NSPoint to = NSMakePoint(g_grabOrigin.x + m.x - g_grabMouse.x, g_grabOrigin.y + m.y - g_grabMouse.y);
  if (NSEvent.pressedMouseButtons & 1) { [p setFrameOrigin:to]; return 1; }
  if (hypot(p.frame.origin.x - g_grabOrigin.x, p.frame.origin.y - g_grabOrigin.y) < 2) return 0; // a click, not a move
  NSPoint end = Settle(p.frame);
  [p setFrame:(NSRect){end, p.frame.size} display:YES animate:NO];
  [NSUserDefaults.standardUserDefaults setObject:NSStringFromPoint(end) forKey:kPanelSpot];
  return 0;
}
