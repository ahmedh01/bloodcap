#pragma once
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <CoreMedia/CoreMedia.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include "engine.h"

BOOL BSOverMenuIcon(CGPoint p); // any thread
void BSPlaceWindow(void); // puts the main window where bs_window_put said, once there is one
float BSPeak(CMSampleBufferRef sb);
// What "Redo that" plays and shows. Seconds are recorded ones
void BSReplayForget(void);
void BSReplaySound(CMSampleBufferRef sb, double at);
BOOL BSReplayPicture(CVPixelBufferRef px, double at);
void BSMicHeard(float peak); // any thread
CMTimebaseRef BSPreviewClock(void); // of what the preview plays, or NULL. Main thread
void BSPreviewMute(BOOL on);
// Pressed keys to show. BSKeyName gives nil for everything that must not be kept, such as typing
NSData *BSKeyLayout(void); // main thread
NSString *BSKeyName(uint16_t code, CGEventFlags flags, NSData *layout); // any thread
void BSPressOn(pid_t only, void (^heard)(NSString *name, CMTime at)); // only this app's keys, or 0 for all. Calls back on the main thread
void BSPressOff(void);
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
