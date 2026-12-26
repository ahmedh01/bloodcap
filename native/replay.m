// Remembers the last few minutes of a recording, so "Redo that" can play and show where it went back to.
// The movie itself cannot be read while it is being written.
#import "common.h"
#include <stdatomic.h>

static const double RATE = 16000, KEEP = 300; // samples a second, seconds
static const double SHOT_EVERY = 0.25; // often enough to look like movement when run backwards
static const CGFloat SHOT_W = 616;

@interface BSShot : NSObject { @public double t; NSData *jpeg; } @end
@implementation BSShot @end

static NSObject *Lock(void) { static NSObject *o; static dispatch_once_t t; dispatch_once(&t, ^{ o = [NSObject new]; }); return o; }
// All behind the lock.
static NSMutableData *g_sound; // int16
static size_t g_first;         // which sample of the recording g_sound starts at
static NSMutableArray<BSShot *> *g_shots;
static uint64_t g_run;         // a picture still being made for an earlier recording is dropped

void BSReplayForget(void) {
  @synchronized(Lock()) { g_sound = [NSMutableData new]; g_first = 0; g_shots = [NSMutableArray new]; g_run++; }
}

void BSReplaySound(CMSampleBufferRef sb, double at) {
  const AudioStreamBasicDescription *d = CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(sb));
  if (!d || d->mFormatID != kAudioFormatLinearPCM || d->mSampleRate < 8000 || at < 0) return;
  struct { AudioBufferList list; AudioBuffer more[31]; } bufs;
  size_t size = 0;
  CMBlockBufferRef hold = NULL;
  if (CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, &size, NULL, 0, NULL, NULL, 0, NULL) != noErr || size > sizeof bufs) return;
  if (CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, NULL, &bufs.list, size, NULL, NULL, 0, &hold) != noErr) return;
  const void *p = bufs.list.mBuffers[0].mData; // the first channel is enough to recognise what was said
  size_t step = MAX(1u, bufs.list.mBuffers[0].mNumberChannels), wide = d->mBitsPerChannel / 8;
  size_t n = p && wide ? bufs.list.mBuffers[0].mDataByteSize / wide / step : 0;
  BOOL isFloat = d->mFormatFlags & kAudioFormatFlagIsFloat;
  if (n && (wide == 4 || (wide == 2 && !isFloat))) @synchronized(Lock()) {
    size_t from = (size_t)llround(at * RATE), have = g_first + g_sound.length / 2, count = (size_t)(n * RATE / d->mSampleRate + 0.5);
    if (from > have && from - have < 32) from = have; // rounding, not a gap
    if (from + count > have) g_sound.length = (from + count - g_first) * 2;
    int16_t *out = g_sound.mutableBytes;
    double ratio = d->mSampleRate / RATE;
    for (size_t k = 0; k < count; k++) {
      if (from + k < g_first) continue;
      size_t a = MIN(n - 1, (size_t)(k * ratio)), b = MIN(n, MAX(a + 1, (size_t)((k + 1) * ratio)));
      float sum = 0;
      for (size_t i = a; i < b; i++) {
        size_t s = i * step;
        sum += isFloat ? ((const float *)p)[s] : wide == 2 ? ((const int16_t *)p)[s] / 32768.0f : ((const int32_t *)p)[s] / 2147483648.0f;
      }
      out[from + k - g_first] = (int16_t)(MAX(-1, MIN(1, sum / (b - a))) * 32767);
    }
    size_t most = (size_t)((KEEP + 60) * RATE);
    if (g_sound.length / 2 > most) {
      size_t drop = g_sound.length / 2 - (size_t)(KEEP * RATE);
      [g_sound replaceBytesInRange:NSMakeRange(0, drop * 2) withBytes:NULL length:0];
      g_first += drop;
    }
  }
  if (hold) CFRelease(hold);
}

static CIContext *Shrinker(void) {
  static CIContext *c; static dispatch_once_t t;
  dispatch_once(&t, ^{ c = [CIContext contextWithOptions:@{kCIContextCacheIntermediates: @NO}]; });
  return c;
}

// Returns whether it was taken. Called often; only one in SHOT_EVERY seconds is.
BOOL BSReplayPicture(CVPixelBufferRef px, double at) {
  static dispatch_queue_t q; static dispatch_once_t once; static atomic_bool busy;
  dispatch_once(&once, ^{ q = dispatch_queue_create("studio.replay", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)); });
  uint64_t run;
  BSShot *s = [BSShot new]; s->t = at;
  @synchronized(Lock()) {
    if (g_shots.count && at - g_shots.lastObject->t < SHOT_EVERY) return NO;
    run = g_run;
  }
  if (atomic_exchange(&busy, true)) return NO;
  CVPixelBufferRetain(px);
  dispatch_async(q, ^{ @autoreleasepool {
    CIImage *im = [CIImage imageWithCVPixelBuffer:px];
    CGFloat k = MIN(1, SHOT_W / im.extent.size.width);
    im = [im imageByApplyingFilter:@"CILanczosScaleTransform" withInputParameters:@{kCIInputScaleKey: @(k)}];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    s->jpeg = [Shrinker() JPEGRepresentationOfImage:im colorSpace:cs options:@{(id)kCGImageDestinationLossyCompressionQuality: @0.7}];
    CGColorSpaceRelease(cs);
    CVPixelBufferRelease(px);
    @synchronized(Lock()) {
      if (s->jpeg && run == g_run) {
        [g_shots addObject:s];
        if (g_shots.count > KEEP / SHOT_EVERY) [g_shots removeObjectAtIndex:0];
      }
    }
    atomic_store(&busy, false);
  } });
  return YES;
}

static CVPixelBufferRef g_out;
static NSData *g_outOf; // the picture g_out was made from
// `slide`, 0 to 1, moves it right by that much of its width with the same picture following, like film being wound back.
uint64_t bs_replay_picture(double t, double slide) {
  NSData *jpeg = nil;
  @synchronized(Lock()) {
    if (g_shots.count && g_shots[0]->t <= t + 1) { // older than what is kept: no picture, rather than a wrong one
      jpeg = g_shots[0]->jpeg;
      for (BSShot *s in g_shots) if (s->t <= t + 0.05) jpeg = s->jpeg;
    }
  }
  if (!jpeg) return 0;
  if (jpeg == g_outOf && g_out && slide <= 0) return (uint64_t)(uintptr_t)g_out;
  @autoreleasepool {
    CIImage *im = [CIImage imageWithData:jpeg];
    CGRect whole = im.extent;
    if (slide > 0) {
      CGFloat pitch = whole.size.width + 16, x = round(slide * pitch); // a dark gap between the pictures
      CIImage *next = [im imageByApplyingTransform:CGAffineTransformMakeTranslation(x - pitch, 0)];
      im = [[im imageByApplyingTransform:CGAffineTransformMakeTranslation(x, 0)] imageByCompositingOverImage:next];
      im = [[im imageByCompositingOverImage:[CIImage imageWithColor:CIColor.blackColor]] imageByCroppingToRect:whole];
    }
    CVPixelBufferRef px = NULL;
    CVPixelBufferCreate(NULL, (size_t)im.extent.size.width, (size_t)im.extent.size.height, kCVPixelFormatType_32BGRA,
      (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}, (id)kCVPixelBufferMetalCompatibilityKey: @YES}, &px);
    if (!px) return 0;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [Shrinker() render:im toCVPixelBuffer:px bounds:im.extent colorSpace:cs];
    CGColorSpaceRelease(cs);
    if (g_out) CVPixelBufferRelease(g_out);
    g_out = px; g_outOf = slide > 0 ? nil : jpeg;
    return (uint64_t)(uintptr_t)px;
  }
}

uint32_t bs_less_motion(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ? 1 : 0; }

static AVAudioPlayer *g_voice, *g_tape; // main thread
void bs_replay_stop(void) { [g_voice stop]; g_voice = nil; [g_tape stop]; g_tape = nil; }
uint32_t bs_replay_playing(void) { return g_voice.playing ? 1 : 0; }

static AVAudioPlayer *Player(NSData *pcm, uint32_t rate) { // one channel of int16
  uint32_t bytes = (uint32_t)pcm.length;
  struct __attribute__((packed)) { char riff[4]; uint32_t size; char wave[8]; uint32_t fmt; uint16_t kind, channels; uint32_t rate, flow; uint16_t frame, bits; char data[4]; uint32_t length; }
    head = {{'R','I','F','F'}, 36 + bytes, {'W','A','V','E','f','m','t',' '}, 16, 1, 1, rate, rate * 2, 2, 16, {'d','a','t','a'}, bytes};
  NSMutableData *wav = [NSMutableData dataWithBytes:&head length:sizeof head];
  [wav appendData:pcm];
  return [[AVAudioPlayer alloc] initWithData:wav error:nil];
}

// A tape being wound back for `seconds`: hiss and a whirr that rise and fall with the card's speed, then a soft clunk.
static NSData *Tape(double seconds, double rate) {
  size_t n = (size_t)((seconds + 0.12) * rate);
  NSMutableData *pcm = [NSMutableData dataWithLength:n * 2];
  int16_t *out = pcm.mutableBytes;
  uint32_t seed = 1;
  double turn = 0, reel = 0, low = 0, band = 0;
  for (size_t i = 0; i < n; i++) {
    double t = i / rate, k = MIN(1, t / seconds), fast = 4 * k * (1 - k); // the slope of the card's easing, 0 to 1
    seed = seed * 1664525 + 1013904223;
    double noise = seed / 2147483648.0 - 1;
    // Hiss through a filter that opens as the tape speeds up.
    double f = 2 * sin(M_PI * (500 + 2300 * fast) / rate);
    low += f * band; band += f * (noise - low - 0.9 * band);
    turn += (180 + 520 * fast) / rate; reel += (6 + 16 * fast) / rate;
    double flutter = 0.7 + 0.3 * sin(2 * M_PI * reel);
    double whirr = sin(2 * M_PI * turn) + 0.4 * sin(4 * M_PI * turn) + 0.2 * sin(6 * M_PI * turn);
    double x = fast * flutter * (0.14 * band + 0.05 * whirr);
    double after = t - (seconds - 0.03);
    if (after > 0) x += 0.09 * exp(-after * 45) * sin(2 * M_PI * 150 * after) + 0.03 * exp(-after * 260) * noise;
    out[i] = (int16_t)(MAX(-1, MIN(1, x * MIN(1, (n - i) / (rate * 0.01)))) * 32767);
  }
  return pcm;
}

uint32_t bs_replay_tape(double seconds, uint32_t hush) {
  bs_replay_stop();
  // System Settings, Sound: "Play user interface sound effects".
  id wanted = [NSUserDefaults.standardUserDefaults objectForKey:@"com.apple.sound.uiaudio.enabled"];
  if (!(seconds > 0 && seconds < 10) || (wanted && ![wanted boolValue])) return 0;
  g_tape = Player(Tape(seconds, 44100), 44100);
  if (hush) g_tape.volume = 0; // tests
  return [g_tape play] ? 1 : 0;
}

uint32_t bs_replay_play(double from, double to, uint32_t hush) {
  [g_voice stop]; g_voice = nil; // the end of the tape may still be sounding
  NSMutableData *pcm = [NSMutableData new];
  @synchronized(Lock()) {
    size_t a = MAX(g_first, (size_t)(MAX(0, from) * RATE)), b = MIN(g_first + g_sound.length / 2, (size_t)(MAX(0, to) * RATE));
    if (b > a) [pcm appendBytes:(const int16_t *)g_sound.bytes + (a - g_first) length:(b - a) * 2];
  }
  size_t n = pcm.length / 2;
  int16_t *s = pcm.mutableBytes;
  int top = 0;
  for (size_t i = 0; i < n; i++) top = MAX(top, abs(s[i]));
  if (n < RATE / 4 || top < 60) return 0; // nothing worth hearing
  // Microphones record a voice quietly; bring it up to where other apps play.
  float gain = MIN(20, 16000.0f / top);
  size_t edge = (size_t)(RATE / 100);
  for (size_t i = 0; i < n; i++) {
    size_t end = MIN(i, n - 1 - i);
    s[i] = (int16_t)(s[i] * gain * (end < edge ? (float)end / edge : 1));
  }
  g_voice = Player(pcm, (uint32_t)RATE);
  if (hush) g_voice.volume = 0; // tests
  return [g_voice play] ? 1 : 0;
}
