// Which microphones there are, and how loud the chosen one is before and during a recording.
#import "common.h"
#include <stdatomic.h>

static _Atomic float g_level; // the loudest since it was last read

void BSMicHeard(float peak) {
  float was = atomic_load(&g_level);
  while (peak > was && !atomic_compare_exchange_weak(&g_level, &was, peak)) {}
}
double bs_mic_level(void) { return atomic_exchange(&g_level, 0); }

// The loudest sample, 0 to 1, whatever PCM layout the device sends.
float BSPeak(CMSampleBufferRef sb) {
  const AudioStreamBasicDescription *d = CMAudioFormatDescriptionGetStreamBasicDescription(CMSampleBufferGetFormatDescription(sb));
  if (!d || d->mFormatID != kAudioFormatLinearPCM) return 0;
  struct { AudioBufferList list; AudioBuffer more[31]; } bufs;
  size_t size = 0; // it refuses any size but the exact one, a larger one too
  CMBlockBufferRef hold = NULL;
  if (CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, &size, NULL, 0, NULL, NULL, 0, NULL) != noErr || size > sizeof bufs) return 0;
  if (CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, NULL, &bufs.list, size, NULL, NULL, 0, &hold) != noErr) return 0;
  BOOL isFloat = d->mFormatFlags & kAudioFormatFlagIsFloat;
  float top = 0;
  for (UInt32 b = 0; b < bufs.list.mNumberBuffers; b++) {
    const void *p = bufs.list.mBuffers[b].mData;
    size_t n = p ? bufs.list.mBuffers[b].mDataByteSize / MAX(1, d->mBitsPerChannel / 8) : 0;
    for (size_t i = 0; i < n; i++) {
      float x = isFloat && d->mBitsPerChannel == 32 ? ((const float *)p)[i]
        : !isFloat && d->mBitsPerChannel == 16 ? ((const int16_t *)p)[i] / 32768.0f
        : !isFloat && d->mBitsPerChannel == 32 ? ((const int32_t *)p)[i] / 2147483648.0f : 0;
      top = MAX(top, fabsf(x));
    }
  }
  if (hold) CFRelease(hold);
  return MIN(1, top);
}

size_t bs_mics(uint8_t *out, size_t cap) {
  @autoreleasepool {
    static AVCaptureDeviceDiscoverySession *found; // keeps itself up to date as things are plugged in
    if (!found) found = [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeMicrophone] mediaType:AVMediaTypeAudio position:AVCaptureDevicePositionUnspecified];
    NSMutableArray *all = [NSMutableArray new];
    for (AVCaptureDevice *d in found.devices) [all addObject:@{@"id": d.uniqueID, @"name": d.localizedName}];
    return BSOutJson(@{@"standard": [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio].uniqueID ?: @"", @"all": all}, out, cap);
  }
}

// ---- listening before a recording, for the level only: nothing is kept ----

@interface BSMicWatch : NSObject <AVCaptureAudioDataOutputSampleBufferDelegate>
@end
@implementation BSMicWatch
- (void)captureOutput:(AVCaptureOutput *)o didOutputSampleBuffer:(CMSampleBufferRef)sb fromConnection:(AVCaptureConnection *)c { BSMicHeard(BSPeak(sb)); }
@end

static dispatch_queue_t WatchQueue(void) {
  static dispatch_queue_t q; static dispatch_once_t once;
  dispatch_once(&once, ^{ q = dispatch_queue_create("studio.mic", DISPATCH_QUEUE_SERIAL); });
  return q;
}
static AVCaptureSession *g_watch; // only on WatchQueue

void bs_mic_watch(const uint8_t *uid, size_t n) {
  NSString *u = BSStr(uid, n);
  dispatch_async(WatchQueue(), ^{ // starting and stopping can take a while
    static BSMicWatch *ear; static dispatch_queue_t heard;
    if (!ear) { ear = [BSMicWatch new]; heard = dispatch_queue_create("studio.mic.level", DISPATCH_QUEUE_SERIAL); }
    [g_watch stopRunning]; g_watch = nil;
    AVCaptureDevice *dev = u.length ? [AVCaptureDevice deviceWithUniqueID:u] : nil;
    AVCaptureDeviceInput *in = dev ? [AVCaptureDeviceInput deviceInputWithDevice:dev error:nil] : nil;
    if (!in) return;
    AVCaptureSession *s = [AVCaptureSession new];
    AVCaptureAudioDataOutput *o = [AVCaptureAudioDataOutput new];
    [o setSampleBufferDelegate:ear queue:heard];
    if (![s canAddInput:in] || ![s canAddOutput:o]) return;
    [s addInput:in]; [s addOutput:o];
    [s startRunning];
    g_watch = s;
  });
}
