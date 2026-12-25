#pragma once
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <CoreMedia/CoreMedia.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include "engine.h"

BOOL BSOverMenuIcon(CGPoint p); // any thread
float BSPeak(CMSampleBufferRef sb);
// What "Redo that" plays and shows. Seconds are recorded ones
void BSReplayForget(void);
void BSReplaySound(CMSampleBufferRef sb, double at);
BOOL BSReplayPicture(CVPixelBufferRef px, double at);
void BSMicHeard(float peak); // any thread
extern _Atomic long BSOutlineWindow; // window number of the outline around a recorded area

static inline NSString *BSStr(const uint8_t *p, size_t n) {
  return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
}
static inline id BSJson(const uint8_t *p, size_t n) {
  return [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:p length:n] options:0 error:nil];
}
static inline size_t BSOut(NSString *s, uint8_t *out, size_t cap) {
  NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
  if (d.length > cap) return 0;
  memcpy(out, d.bytes, d.length);
  return d.length;
}
static inline size_t BSOutJson(id obj, uint8_t *out, size_t cap) {
  NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
  if (!d || d.length > cap) return 0;
  memcpy(out, d.bytes, d.length);
  return d.length;
}
