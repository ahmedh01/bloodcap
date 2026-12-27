// Records a voice while the preview plays, into a sound file of its own, and says how the two line up.
#import "common.h"

static CMClockRef Host(void) { return CMClockGetHostTimeClock(); }
static double Now(void) { return CMTimeGetSeconds(CMClockGetTime(Host())); }

@interface BSVoice : NSObject <AVCaptureAudioDataOutputSampleBufferDelegate> {
@public
  dispatch_queue_t q; // everything below is only touched on it
  NSString *path;
  AVCaptureSession *session;
  AVAssetWriter *writer;
  AVAssetWriterInput *input;
  dispatch_source_t timer;
  BOOL fake, on, mapped, failed;
  CMTime start;       // of the first sound kept, by the microphone's clock
  double first, kept; // the same by the Mac's clock, and how many seconds were kept
  double offset;      // the player's second is the Mac's second plus this
  int64_t made;
}
@end
@implementation BSVoice

- (void)keep:(CMSampleBufferRef)sb at:(double)host {
  BSMicHeard(BSPeak(sb));
  if (!on || failed) return;
  CMTime t = CMSampleBufferGetPresentationTimeStamp(sb);
  if (!writer) {
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:path] fileType:AVFileTypeAppleM4A error:nil];
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:@{AVFormatIDKey: @(kAudioFormatMPEG4AAC), AVSampleRateKey: @48000, AVNumberOfChannelsKey: @1, AVEncoderBitRateKey: @128000}];
    in.expectsMediaDataInRealTime = YES;
    if (!w || ![w canAddInput:in]) { failed = YES; return; }
    [w addInput:in];
    if (![w startWriting]) { failed = YES; return; }
    [w startSessionAtSourceTime:t];
    writer = w; input = in; start = t; first = host;
  }
  if (input.readyForMoreMediaData && [input appendSampleBuffer:sb]) kept = CMTimeGetSeconds(CMTimeSubtract(t, start)) + CMTimeGetSeconds(CMSampleBufferGetDuration(sb));
}

- (void)captureOutput:(AVCaptureOutput *)o didOutputSampleBuffer:(CMSampleBufferRef)sb fromConnection:(AVCaptureConnection *)c {
  // A microphone can run on a clock of its own.
  CMTime t = CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sb), session.synchronizationClock ?: Host(), Host());
  [self keep:sb at:CMTimeGetSeconds(t)];
}

// For tests: a beep at the start of every whole second of the video.
- (void)beep {
  enum { N = 2400 };
  double host = first > 0 ? first + made / 48000.0 : Now();
  float buf[N];
  for (int i = 0; i < N; i++) {
    double t = host + i / 48000.0 + offset;
    buf[i] = mapped && t - floor(t) < 0.2 ? 0.4f * sinf((float)((made + i) % 48000) * 2 * (float)M_PI * 440 / 48000) : 0;
  }
  AudioStreamBasicDescription d = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 4, 1, 4, 1, 32, 0};
  CMAudioFormatDescriptionRef fmt = NULL; CMBlockBufferRef bb = NULL; CMSampleBufferRef sb = NULL;
  CMAudioFormatDescriptionCreate(NULL, &d, 0, NULL, 0, NULL, NULL, &fmt);
  CMBlockBufferCreateWithMemoryBlock(NULL, NULL, sizeof buf, NULL, NULL, 0, sizeof buf, kCMBlockBufferAssureMemoryNowFlag, &bb);
  CMBlockBufferReplaceDataBytes(buf, bb, 0, sizeof buf);
  CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, bb, fmt, N, CMTimeMake(made, 48000), NULL, &sb);
  if (sb) { [self keep:sb at:host]; CFRelease(sb); }
  if (on) made += N;
  if (bb) CFRelease(bb);
  if (fmt) CFRelease(fmt);
}
@end

static BSVoice *g_voice; // main thread

int32_t bs_voice_open(const uint8_t *path, size_t n, const uint8_t *mic, size_t micN, uint32_t fake) {
  bs_voice_drop();
  BSVoice *v = [BSVoice new];
  v->q = dispatch_queue_create("studio.voice", DISPATCH_QUEUE_SERIAL);
  v->path = BSStr(path, n);
  v->fake = fake != 0;
  if (!fake) {
    AVCaptureDevice *dev = [AVCaptureDevice deviceWithUniqueID:BSStr(mic, micN)];
    AVCaptureDeviceInput *in = dev ? [AVCaptureDeviceInput deviceInputWithDevice:dev error:nil] : nil;
    AVCaptureAudioDataOutput *o = [AVCaptureAudioDataOutput new];
    o.audioSettings = @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @48000, AVNumberOfChannelsKey: @1, AVLinearPCMBitDepthKey: @32, AVLinearPCMIsFloatKey: @YES, AVLinearPCMIsNonInterleaved: @NO, AVLinearPCMIsBigEndianKey: @NO};
    AVCaptureSession *s = [AVCaptureSession new];
    if (!in || ![s canAddInput:in] || ![s canAddOutput:o]) return -1;
    [s addInput:in]; [s addOutput:o];
    [o setSampleBufferDelegate:v queue:v->q];
    v->session = s;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [s startRunning]; });
  }
  BSPreviewMute(YES); // or the microphone would hear the video too
  g_voice = v;
  return 0;
}

void bs_voice_go(void) {
  BSVoice *v = g_voice;
  if (!v || v->timer) return;
  CMTimebaseRef video = BSPreviewClock();
  if (video) CFRetain(video);
  v->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, v->q);
  dispatch_source_set_timer(v->timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 20, NSEC_PER_MSEC);
  __weak BSVoice *weak = v;
  dispatch_source_set_event_handler(v->timer, ^{ @autoreleasepool {
    BSVoice *me = weak;
    // Only while it plays; it stops by itself at the end.
    if (me && video && CMTimebaseGetRate(video) == 1) { me->offset = CMTimeGetSeconds(CMTimebaseGetTime(video)) - Now(); me->mapped = YES; }
    if (me && me->fake) [me beep];
  } });
  dispatch_source_set_cancel_handler(v->timer, ^{ if (video) CFRelease(video); });
  dispatch_resume(v->timer);
  dispatch_async(v->q, ^{ v->on = YES; });
}

static void Close(BSVoice *v) {
  if (v->timer) dispatch_source_cancel(v->timer);
  AVCaptureSession *s = v->session;
  if (s) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [s stopRunning]; });
  BSPreviewMute(NO);
}

size_t bs_voice_stop(uint8_t *out, size_t cap) {
  BSVoice *v = g_voice; g_voice = nil;
  if (!v) return 0;
  Close(v);
  __block AVAssetWriter *w = nil;
  dispatch_sync(v->q, ^{ v->on = NO; w = v->failed ? nil : v->writer; [v->input markAsFinished]; });
  if (!w) return 0;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
  dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  if (w.status != AVAssetWriterStatusCompleted || !v->mapped) return 0;
  return BSOutJson(@{@"seconds": @(v->kept), @"at": @(v->first + v->offset)}, out, cap);
}

void bs_voice_drop(void) {
  BSVoice *v = g_voice; g_voice = nil;
  if (!v) return;
  Close(v);
  dispatch_sync(v->q, ^{ v->on = NO; if (v->writer.status == AVAssetWriterStatusWriting) [v->writer cancelWriting]; }); // takes its file away
}

double bs_sound_seconds(const uint8_t *path, size_t n) {
  AVAudioFile *f = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:BSStr(path, n)] error:nil];
  return f ? f.length / f.processingFormat.sampleRate : 0;
}
