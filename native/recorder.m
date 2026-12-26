// Screen, system audio, microphone, camera and pointer capture with gapless pause/resume.
#import "common.h"
#include <mach/mach_time.h>

typedef NS_ENUM(int, RecState) { RecIdle, RecStarting, RecRunning, RecPaused, RecStopping, RecDone, RecFailed };

static CMTime HostNow(void) { return CMClockGetTime(CMClockGetHostTimeClock()); }

@interface BSRecorder : NSObject <SCStreamOutput, SCStreamDelegate, AVCaptureVideoDataOutputSampleBufferDelegate>
@end

@implementation BSRecorder {
@public
  dispatch_queue_t _q;
  RecState _state;
  NSString *_error;
  NSDictionary *_cfg;
  // Time mapping: output time = host time - _base - _skipped.
  BOOL _based, _paused;
  CMTime _base, _skipped, _pauseAt, _resumeAt, _lastVideo, _lastSys, _lastMic, _lastCam;
  double _finalSeconds;
  SCStream *_stream;
  AVAssetWriter *_writer, *_camWriter;
  AVAssetWriterInput *_video, *_sys, *_mic, *_cam;
  CVPixelBufferRef _held;
  CMVideoFormatDescriptionRef _heldFmt;
  AVCaptureSession *_camSession;
  int _camFrames;
  dispatch_source_t _pointer, _fake;
  FILE *_pointerFile;
  CGRect _area;
  uint32_t _windowId;
  int _pointerTick;
  FILE *_keysFile; // opened by the first key worth keeping
  int _fakeKey;
  BOOL _wasDown, _ownClick;
  size_t _w, _h;
  uint64_t _fakeFrame;
  BOOL _heard;    // the microphone has made a sound
  double _loudAt; // and when it last did, in recorded seconds
  BOOL _fresh;    // the held picture has not been remembered for "Redo that" yet
  // The mouse an agent leads: from, to, and the recorded seconds it moves between.
  double _ax, _ay, _bx, _by, _a, _b;
  BOOL _press;
  NSMutableData *_loud; // floats: the loudest sound in each LOUD_STEP of the recording
}

- (instancetype)init {
  if ((self = [super init])) {
    _q = dispatch_queue_create("studio.recorder", DISPATCH_QUEUE_SERIAL);
    _error = @"";
  }
  return self;
}

- (void)failWith:(NSString *)why {
  if (_state == RecDone || _state == RecFailed || _state == RecIdle) return;
  _error = why ?: @"recording failed";
  // Keep whatever was captured: finish the file, then report the failure.
  if (_based) { [self finishAs:RecDone]; } else { [self teardown]; _state = RecFailed; }
}

- (void)teardown {
  if (_pointer) { dispatch_source_cancel(_pointer); _pointer = nil; }
  if (_fake) { dispatch_source_cancel(_fake); _fake = nil; }
  if (_pointerFile) { fclose(_pointerFile); _pointerFile = NULL; }
  if ([_cfg[@"keys"] boolValue] && ![_cfg[@"synthetic"] boolValue]) BSPressOff();
  if (_keysFile) { fclose(_keysFile); _keysFile = NULL; }
  if (_stream) { [_stream stopCaptureWithCompletionHandler:^(NSError *e) {}]; _stream = nil; }
  if (_camSession) {
    AVCaptureSession *s = _camSession; _camSession = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [s stopRunning]; });
  }
  if (_held) { CVPixelBufferRelease(_held); _held = NULL; }
  if (_heldFmt) { CFRelease(_heldFmt); _heldFmt = NULL; }
}

- (BOOL)openWriters {
  NSString *dir = _cfg[@"dir"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSError *err = nil;
  NSURL *url = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"screen.mov"]];
  _writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:&err];
  if (!_writer) { [self failWith:err.localizedDescription]; return NO; }
  _writer.movieFragmentInterval = CMTimeMake(5, 1); // a crash loses seconds, not the take
  NSInteger rate = MIN(60000000, MAX(8000000, (NSInteger)(_w * _h * 6)));
  _video = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
    AVVideoCodecKey: AVVideoCodecTypeHEVC, AVVideoWidthKey: @(_w), AVVideoHeightKey: @(_h),
    AVVideoColorPropertiesKey: @{AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
      AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2},
    AVVideoCompressionPropertiesKey: @{AVVideoAverageBitRateKey: @(rate), AVVideoMaxKeyFrameIntervalKey: @30,
      AVVideoExpectedSourceFrameRateKey: @60, AVVideoAllowFrameReorderingKey: @NO}}];
  _video.expectsMediaDataInRealTime = YES;
  [_writer addInput:_video];
  NSDictionary *(^aac)(int) = ^(int ch) {
    return @{AVFormatIDKey: @(kAudioFormatMPEG4AAC), AVSampleRateKey: @48000, AVNumberOfChannelsKey: @(ch), AVEncoderBitRateKey: @(ch * 96000)};
  };
  if ([_cfg[@"system"] boolValue]) {
    _sys = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:aac(2)];
    _sys.expectsMediaDataInRealTime = YES; [_writer addInput:_sys];
  }
  if ([_cfg[@"mic"] boolValue]) {
    _mic = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:aac(1)];
    _mic.expectsMediaDataInRealTime = YES; [_writer addInput:_mic];
  }
  if (![_writer startWriting]) { [self failWith:_writer.error.localizedDescription]; return NO; }
  [_writer startSessionAtSourceTime:kCMTimeZero];
  _pointerFile = fopen([dir stringByAppendingPathComponent:@"pointer.bin"].fileSystemRepresentation, "wb");
  if (_pointerFile) setvbuf(_pointerFile, NULL, _IOFBF, 1024); // about half a second, all a crash can lose
  return YES;
}

// ---- time mapping (always on _q) ----

- (BOOL)map:(CMTime)pts to:(CMTime *)out {
  if (!_based || _paused || _state != RecRunning) return NO;
  if (CMTIME_IS_VALID(_resumeAt) && CMTimeCompare(pts, _resumeAt) < 0) return NO; // captured before the resume
  CMTime t = CMTimeSubtract(CMTimeSubtract(pts, _base), _skipped);
  if (t.value < 0) return NO;
  *out = t;
  return YES;
}

- (double)seconds {
  if (_state == RecDone) return _finalSeconds;
  if (!_based) return 0;
  CMTime end = _paused ? _pauseAt : HostNow();
  return MAX(0, CMTimeGetSeconds(CMTimeSubtract(CMTimeSubtract(end, _base), _skipped)));
}

- (void)putFrame:(CVPixelBufferRef)px at:(CMTime)t {
  if (CMTIME_IS_VALID(_lastVideo) && CMTimeCompare(t, _lastVideo) <= 0) return;
  if (!_video.readyForMoreMediaData) return;
  CMSampleTimingInfo ti = {kCMTimeInvalid, t, kCMTimeInvalid};
  CMVideoFormatDescriptionRef fmt = NULL;
  CMSampleBufferRef sb = NULL;
  if (_heldFmt && CMVideoFormatDescriptionMatchesImageBuffer(_heldFmt, px)) {
    fmt = (CMVideoFormatDescriptionRef)CFRetain(_heldFmt);
  } else {
    CMVideoFormatDescriptionCreateForImageBuffer(NULL, px, &fmt);
    if (_heldFmt) CFRelease(_heldFmt);
    _heldFmt = fmt ? (CMVideoFormatDescriptionRef)CFRetain(fmt) : NULL;
  }
  if (!fmt) return;
  CMSampleBufferCreateReadyWithImageBuffer(NULL, px, fmt, &ti, &sb);
  CFRelease(fmt);
  if (!sb) return;
  if ([_video appendSampleBuffer:sb]) _lastVideo = t;
  else if (_writer.status == AVAssetWriterStatusFailed) [self failWith:_writer.error.localizedDescription];
  CFRelease(sb);
}

- (void)takeVideo:(CVPixelBufferRef)px pts:(CMTime)pts {
  if (_state == RecStarting) { _base = pts; _skipped = kCMTimeZero; _based = YES; _state = RecRunning; }
  CVPixelBufferRetain(px);
  if (_held) CVPixelBufferRelease(_held);
  _held = px; _fresh = YES;
  CMTime t;
  if ([self map:pts to:&t]) [self putFrame:px at:t];
  [self remember];
}

- (void)remember {
  if (_fresh && _held && _based && !_paused && _state == RecRunning && BSReplayPicture(_held, [self seconds])) _fresh = NO;
}

- (void)takeAudio:(CMSampleBufferRef)sb input:(AVAssetWriterInput *)input last:(CMTime *)last {
  CMTime t;
  if (!input || ![self map:CMSampleBufferGetPresentationTimeStamp(sb) to:&t]) return;
  if (CMTIME_IS_VALID(*last) && CMTimeCompare(t, *last) <= 0) return;
  if (!input.readyForMoreMediaData) return;
  CMSampleTimingInfo ti;
  if (CMSampleBufferGetSampleTimingInfo(sb, 0, &ti) != noErr) return;
  ti.presentationTimeStamp = t; ti.decodeTimeStamp = kCMTimeInvalid;
  CMSampleBufferRef copy = NULL;
  if (CMSampleBufferCreateCopyWithNewTiming(NULL, sb, 1, &ti, &copy) != noErr || !copy) return;
  if ([input appendSampleBuffer:copy]) *last = t;
  CFRelease(copy);
}

static const double LOUD_STEP = 0.05;

- (void)noteLoudness:(float)peak of:(CMSampleBufferRef)sb {
  CMTime t;
  if (![self map:CMSampleBufferGetPresentationTimeStamp(sb) to:&t]) return;
  double from = CMTimeGetSeconds(t), len = CMTimeGetSeconds(CMSampleBufferGetDuration(sb));
  BSReplaySound(sb, from);
  size_t a = (size_t)(from / LOUD_STEP), b = (size_t)((from + (len > 0 && len < 1 ? len : 0)) / LOUD_STEP);
  if (_loud.length < (b + 1) * sizeof(float)) _loud.length = (b + 1) * sizeof(float);
  float *all = _loud.mutableBytes;
  for (size_t i = a; i <= b; i++) all[i] = MAX(all[i], peak);
}

- (void)takeMic:(CMSampleBufferRef)sb {
  float peak = BSPeak(sb);
  [self noteLoudness:peak of:sb];
  BSMicHeard(peak);
  if (_based && peak > 0.0003f) { _heard = YES; _loudAt = [self seconds]; } // -70 dB; a quiet room is about -55
  [self takeAudio:sb input:_mic last:&_lastMic];
}

// ---- ScreenCaptureKit ----

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type {
  if (!CMSampleBufferIsValid(sb)) return;
  if (type == SCStreamOutputTypeScreen) {
    NSArray *att = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sb, false);
    NSNumber *status = [att.firstObject objectForKey:SCStreamFrameInfoStatus];
    CVPixelBufferRef px = CMSampleBufferGetImageBuffer(sb);
    if (px && status.integerValue == SCFrameStatusComplete) [self takeVideo:px pts:CMSampleBufferGetPresentationTimeStamp(sb)];
  } else if (type == SCStreamOutputTypeAudio) {
    [self takeAudio:sb input:_sys last:&_lastSys];
  } else if (@available(macOS 15.0, *)) {
    if (type == SCStreamOutputTypeMicrophone) [self takeMic:sb];
  }
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
  dispatch_async(_q, ^{ if (self->_stream == stream) [self failWith:error.localizedDescription]; });
}

- (void)openStream {
  [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *c, NSError *e) {
    dispatch_async(self->_q, ^{
      if (self->_state != RecStarting) return;
      if (!c) { [self failWith:e.localizedDescription]; return; }
      uint32_t win = [self->_cfg[@"window"] unsignedIntValue], disp = [self->_cfg[@"display"] unsignedIntValue];
      SCContentFilter *filter = nil;
      CGRect source = CGRectNull; // the part of the display to record, if not all of it
      if (win) {
        for (SCWindow *w in c.windows) if (w.windowID == win) {
          filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:w];
          self->_area = w.frame; self->_windowId = win;
        }
      } else {
        SCDisplay *pick = nil;
        for (SCDisplay *d in c.displays) if (d.displayID == disp) pick = d;
        NSDictionary *part = self->_cfg[@"area"];
        BOOL cut = [part[@"w"] doubleValue] > 0;
        if (!pick && !cut) pick = c.displays.firstObject;
        if (pick) {
          NSMutableArray *mine = [NSMutableArray new]; // never film our own controls
          for (SCRunningApplication *a in c.applications) if (a.processID == getpid()) [mine addObject:a];
          if (getenv("BLOODCAP_FILM")) { // macOS takes a second copy of this app for the same one, so to film it leave out only our windows
            NSMutableArray *ours = [NSMutableArray new];
            for (SCWindow *w in c.windows) if (w.owningApplication.processID == getpid()) [ours addObject:w];
            filter = [[SCContentFilter alloc] initWithDisplay:pick excludingWindows:ours];
          } else filter = [[SCContentFilter alloc] initWithDisplay:pick excludingApplications:mine exceptingWindows:@[]];
          self->_area = pick.frame;
          if (cut) {
            source = CGRectIntersection(CGRectMake([part[@"x"] doubleValue], [part[@"y"] doubleValue], [part[@"w"] doubleValue], [part[@"h"] doubleValue]), (CGRect){CGPointZero, pick.frame.size});
            if (CGRectIsNull(source) || source.size.width < 16 || source.size.height < 16) { [self failWith:@"That area is not on the screen."]; return; }
            self->_area = CGRectOffset(source, pick.frame.origin.x, pick.frame.origin.y);
          }
        }
      }
      if (!filter) { [self failWith:@"That screen or window is no longer available."]; return; }
      float scale = filter.pointPixelScale > 0 ? filter.pointPixelScale : 2;
      self->_w = ((size_t)(self->_area.size.width * scale)) & ~1ul;
      self->_h = ((size_t)(self->_area.size.height * scale)) & ~1ul;
      if (![self openWriters]) return;
      SCStreamConfiguration *sc = [SCStreamConfiguration new];
      sc.width = self->_w; sc.height = self->_h;
      if (!CGRectIsNull(source)) sc.sourceRect = source;
      sc.minimumFrameInterval = CMTimeMake(1, 60);
      sc.pixelFormat = kCVPixelFormatType_32BGRA;
      sc.colorSpaceName = kCGColorSpaceSRGB;
      sc.showsCursor = NO; // the pointer is redrawn, smoothed, in the editor
      sc.queueDepth = 6;
      sc.capturesAudio = self->_sys != nil;
      sc.excludesCurrentProcessAudio = YES;
      sc.sampleRate = 48000; sc.channelCount = 2;
      if (@available(macOS 15.0, *)) {
        sc.captureMicrophone = self->_mic != nil;
        NSString *mic = self->_cfg[@"mic_id"];
        if (mic.length && [AVCaptureDevice deviceWithUniqueID:mic]) sc.microphoneCaptureDeviceID = mic; // else the one macOS uses
      }
      SCStream *s = [[SCStream alloc] initWithFilter:filter configuration:sc delegate:self];
      NSError *err = nil;
      [s addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:self->_q error:&err];
      if (self->_sys) [s addStreamOutput:self type:SCStreamOutputTypeAudio sampleHandlerQueue:self->_q error:&err];
      if (@available(macOS 15.0, *)) if (self->_mic) [s addStreamOutput:self type:SCStreamOutputTypeMicrophone sampleHandlerQueue:self->_q error:&err];
      if (err) { [self failWith:err.localizedDescription]; return; }
      self->_stream = s;
      [self openCamera:self->_cfg[@"camera"]];
      [self openPointer];
      [self openKeys];
      [s startCaptureWithCompletionHandler:^(NSError *e2) {
        if (e2) dispatch_async(self->_q, ^{ [self failWith:e2.localizedDescription]; });
      }];
    });
  }];
}

// ---- camera ----

- (void)openCamera:(NSString *)uid {
  if (!uid.length || _camSession) return; // already warm from the countdown
  AVCaptureDevice *dev = [AVCaptureDevice deviceWithUniqueID:uid];
  AVCaptureDeviceInput *in = dev ? [AVCaptureDeviceInput deviceInputWithDevice:dev error:nil] : nil;
  if (!in) return;
  AVCaptureSession *s = [AVCaptureSession new];
  AVCaptureVideoDataOutput *o = [AVCaptureVideoDataOutput new];
  o.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
  [o setSampleBufferDelegate:self queue:_q];
  if (![s canAddInput:in] || ![s canAddOutput:o]) return;
  [s addInput:in]; [s addOutput:o];
  // Sharp enough to fill the video. What a camera can do is known once it is in the session.
  for (AVCaptureSessionPreset z in @[AVCaptureSessionPreset1920x1080, AVCaptureSessionPreset1280x720])
    if ([s canSetSessionPreset:z]) { s.sessionPreset = z; break; }
  _camSession = s; _camFrames = 0;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [s startRunning]; });
}

- (void)captureOutput:(AVCaptureOutput *)o didOutputSampleBuffer:(CMSampleBufferRef)sb fromConnection:(AVCaptureConnection *)c {
  if (_camFrames < 15) { _camFrames++; return; } // a camera that has just woken sends black, then dark, frames
  CMTime t;
  if (![self map:CMSampleBufferGetPresentationTimeStamp(sb) to:&t]) return;
  if (!_camWriter) {
    CVPixelBufferRef px = CMSampleBufferGetImageBuffer(sb);
    if (!px) return;
    NSURL *url = [NSURL fileURLWithPath:[_cfg[@"dir"] stringByAppendingPathComponent:@"camera.mov"]];
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:nil];
    _cam = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
      AVVideoCodecKey: AVVideoCodecTypeHEVC, AVVideoWidthKey: @(CVPixelBufferGetWidth(px)), AVVideoHeightKey: @(CVPixelBufferGetHeight(px))}];
    _cam.expectsMediaDataInRealTime = YES;
    [w addInput:_cam];
    w.movieFragmentInterval = CMTimeMake(5, 1);
    if (![w startWriting]) { _camSession = nil; return; }
    [w startSessionAtSourceTime:kCMTimeZero];
    _camWriter = w;
    t = kCMTimeZero; // the first camera frame also covers the camera's warm-up
  }
  if (CMTIME_IS_VALID(_lastCam) && CMTimeCompare(t, _lastCam) <= 0) return;
  if (!_cam.readyForMoreMediaData) return;
  CMSampleTimingInfo ti = {kCMTimeInvalid, t, kCMTimeInvalid};
  CMSampleBufferRef copy = NULL;
  if (CMSampleBufferCreateCopyWithNewTiming(NULL, sb, 1, &ti, &copy) == noErr && copy) {
    if ([_cam appendSampleBuffer:copy]) _lastCam = t;
    CFRelease(copy);
  }
}

// ---- pointer: 16-byte records {t_us, (x+1)*1e6, (y+1)*1e6, buttons}, x and y relative to the captured area ----

- (void)writePointerX:(double)x y:(double)y down:(uint32_t)down at:(double)sec {
  if (!_pointerFile) return;
  x = MIN(2, MAX(-1, x)); y = MIN(2, MAX(-1, y));
  uint32_t r[4] = {(uint32_t)(sec * 1e6), (uint32_t)((x + 1) * 1e6), (uint32_t)((y + 1) * 1e6), down};
  fwrite(r, sizeof r, 1, _pointerFile);
}

// ---- pressed keys: "seconds name" lines ----

- (void)takeKey:(NSString *)name at:(CMTime)when {
  CMTime t;
  if (![self map:when to:&t]) return;
  if (!_keysFile) _keysFile = fopen([_cfg[@"dir"] stringByAppendingPathComponent:@"keys.txt"].fileSystemRepresentation, "w");
  if (!_keysFile) return;
  fprintf(_keysFile, "%.3f %s\n", CMTimeGetSeconds(t), name.UTF8String);
  fflush(_keysFile);
}

- (void)openKeys {
  if (![_cfg[@"keys"] boolValue]) return;
  pid_t only = 0;
  if (_windowId) {
    NSArray *info = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, _windowId));
    only = [info.firstObject[(id)kCGWindowOwnerPID] intValue];
  }
  NSDictionary *mine = _cfg;
  BSPressOn(only, ^(NSString *name, CMTime at) {
    dispatch_async(self->_q, ^{ if (self->_cfg == mine) [self takeKey:name at:at]; });
  });
}

// Typing, shortcuts and special keys, through the same sieve as real ones.
- (void)fakeKeys:(double)s at:(CMTime)now {
  static const struct { double t; uint16_t code; CGEventFlags flags; } script[] = {
    {0.3, 4, 0}, {0.4, 32, kCGEventFlagMaskShift}, {0.5, 45, 0}, {0.6, 19, 0}, {0.7, 14, kCGEventFlagMaskAlternate}, {0.8, 49, 0}, {0.85, 51, 0}, // hU n2 é, space, delete
    {1.0, 1, kCGEventFlagMaskCommand}, {1.1, 35, kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand}, // ⌘S, then our own pause
    {1.8, 125, 0}, {2.0, 125, 0}, {2.1, 125, 0}, {2.6, 36, 0}}; // ↓ ↓ ↓ Return
  while (_fakeKey < (int)(sizeof script / sizeof *script) && s >= script[_fakeKey].t) {
    NSString *name = BSKeyName(script[_fakeKey].code, script[_fakeKey].flags, _cfg[@"layout"]);
    _fakeKey++;
    if (name) [self takeKey:name at:now];
  }
}

// Our panel is left out of the picture, so a click on it (pause, stop) must not look like a click there.
static BOOL OverOwnWindow(CGPoint p) {
  if (BSOverMenuIcon(p)) return YES; // macOS may draw the icon in a window that is not ours
  NSArray *all = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
  for (NSDictionary *w in all) {
    CGRect r;
    if ([w[(id)kCGWindowNumber] longValue] == BSOutlineWindow) continue; // clicks go through it
    if ([w[(id)kCGWindowOwnerPID] intValue] == getpid() &&
        CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r) && CGRectContainsPoint(r, p)) return YES;
  }
  return NO;
}

// Where the led mouse is at a recorded second: a gentle start and stop, along a slight curve.
- (CGPoint)ledAt:(double)s {
  double k = _b > _a ? MIN(1, MAX(0, (s - _a) / (_b - _a))) : 1;
  k = k * k * k * (k * (k * 6 - 15) + 10);
  double dx = _bx - _ax, dy = _by - _ay, bend = 0.06 * sin(M_PI * k);
  return CGPointMake(_ax + dx * k - dy * bend, _ay + dy * k + dx * bend);
}

static const double PRESS_AFTER = 0.08, PRESS_FOR = 0.12;

- (double)leadTo:(CGPoint)p click:(BOOL)click {
  if (_state != RecRunning || ![_cfg[@"led"] boolValue]) return -1;
  if (_paused) return -2;
  double s = [self seconds];
  CGPoint from = [self ledAt:s];
  _ax = from.x; _ay = from.y; _bx = MIN(1, MAX(0, p.x)); _by = MIN(1, MAX(0, p.y));
  double far = hypot(_bx - _ax, _by - _ay);
  _a = s; _b = s + (far < 0.002 ? 0 : 0.4 + 0.55 * far); _press = click;
  return _b - _a + (click ? PRESS_AFTER + PRESS_FOR : 0);
}

- (void)openPointer {
  _pointer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _q);
  dispatch_source_set_timer(_pointer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 120, NSEC_PER_MSEC);
  dispatch_source_set_event_handler(_pointer, ^{
    if (self->_state != RecRunning || self->_paused) return;
    [self remember]; // a screen that has gone still sends no more frames
    if (self->_windowId && self->_pointerTick++ % 30 == 0) { // follow the window if it moves
      NSArray *info = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, self->_windowId));
      CGRect r;
      NSDictionary *b = info.firstObject[(id)kCGWindowBounds];
      if (b && CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)b, &r) && r.size.width > 1) self->_area = r;
    }
    if ([self->_cfg[@"led"] boolValue]) {
      double s = [self seconds];
      CGPoint p = [self ledAt:s];
      [self writePointerX:p.x y:p.y down:self->_press && s >= self->_b + PRESS_AFTER && s < self->_b + PRESS_AFTER + PRESS_FOR at:s];
      return;
    }
    CGEventRef e = CGEventCreate(NULL);
    CGPoint p = CGEventGetLocation(e);
    CFRelease(e);
    BOOL down = CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState, kCGMouseButtonLeft);
    if (down && !self->_wasDown) self->_ownClick = OverOwnWindow(p);
    self->_wasDown = down;
    if (self->_ownClick) down = NO;
    [self writePointerX:(p.x - self->_area.origin.x) / self->_area.size.width
                      y:(p.y - self->_area.origin.y) / self->_area.size.height down:down at:[self seconds]];
  });
  dispatch_resume(_pointer);
}

// ---- synthetic source: drives the same writer, time mapping and pause path with no permissions ----

- (void)openFake {
  _w = 1280; _h = 720; _area = CGRectMake(0, 0, 1280, 720);
  if (![self openWriters]) return;
  _fake = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _q);
  dispatch_source_set_timer(_fake, DISPATCH_TIME_NOW, NSEC_PER_SEC / 30, NSEC_PER_MSEC);
  uint32_t hue = [_cfg[@"hue"] unsignedIntValue];
  dispatch_source_set_event_handler(_fake, ^{ @autoreleasepool {
    CMTime now = HostNow();
    CVPixelBufferRef px = NULL;
    CVPixelBufferCreate(NULL, 1280, 720, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &px);
    CVPixelBufferLockBaseAddress(px, 0);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef g = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(px), 1280, 720, 8, CVPixelBufferGetBytesPerRow(px), cs, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    NSGraphicsContext *old = NSGraphicsContext.currentContext;
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:g flipped:NO];
    [[NSColor colorWithWhite:0.97 alpha:1] setFill]; NSRectFill(NSMakeRect(0, 0, 1280, 720));
    [[NSColor colorWithHue:hue / 360.0 saturation:0.65 brightness:0.75 alpha:1] setFill]; NSRectFill(NSMakeRect(0, 660, 1280, 60));
    for (int i = 0; i < 5; i++) {
      [[NSColor colorWithHue:hue / 360.0 saturation:0.12 brightness:0.92 alpha:1] setFill];
      [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(60, 520 - i * 110, 1160, 86) xRadius:12 yRadius:12] fill];
      [[NSString stringWithFormat:@"Row %d", i + 1] drawAtPoint:NSMakePoint(84, 550 - i * 110) withAttributes:@{NSFontAttributeName: [NSFont boldSystemFontOfSize:24]}];
    }
    double s = self->_based ? [self seconds] : 0;
    [[NSString stringWithFormat:@"%@  %.1fs", self->_cfg[@"label"] ?: @"Test clip", s] drawAtPoint:NSMakePoint(24, 674) withAttributes:@{NSFontAttributeName: [NSFont boldSystemFontOfSize:26], NSForegroundColorAttributeName: NSColor.whiteColor}];
    NSGraphicsContext.currentContext = old;
    CGContextRelease(g); CGColorSpaceRelease(cs);
    CVPixelBufferUnlockBaseAddress(px, 0);
    [self takeVideo:px pts:now];
    CVPixelBufferRelease(px);
    if (self->_paused || self->_state != RecRunning) return;
    s = [self seconds];
    if ([self->_cfg[@"keys"] boolValue]) [self fakeKeys:s at:now];
    if ([self->_cfg[@"led"] boolValue]) {
      CGPoint p = [self ledAt:s];
      [self writePointerX:p.x y:p.y down:self->_press && s >= self->_b + PRESS_AFTER && s < self->_b + PRESS_AFTER + PRESS_FOR at:s];
      self->_fakeFrame++;
      return;
    }
    // The pointer glides between two targets and clicks at 1.5 s and 3.5 s.
    double k = MIN(1, MAX(0, s < 2.5 ? s / 1.2 : (s - 2.5) / 0.8)); k = k * k * (3 - 2 * k);
    double x = s < 2.5 ? 0.5 + (0.22 - 0.5) * k : 0.22 + (0.8 - 0.22) * k, y = s < 2.5 ? 0.5 + (0.3 - 0.5) * k : 0.3 + (0.72 - 0.3) * k;
    BOOL down = (s > 1.5 && s < 1.6) || (s > 3.5 && s < 3.6);
    [self writePointerX:x y:y down:down at:s];
    if (self->_mic) [self fakeTone:now];
    self->_fakeFrame++;
  } });
  dispatch_resume(_fake);
}

- (void)fakeTone:(CMTime)pts {
  AudioStreamBasicDescription d = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 4, 1, 4, 1, 32, 0};
  CMAudioFormatDescriptionRef fmt = NULL; CMBlockBufferRef bb = NULL; CMSampleBufferRef sb = NULL;
  CMAudioFormatDescriptionCreate(NULL, &d, 0, NULL, 0, NULL, NULL, &fmt);
  float buf[1600];
  double s = [self seconds];
  float loud = [_cfg[@"hush"] boolValue] ? 0 : [_cfg[@"talk"] boolValue] && s >= 2 && s < 3 ? 0.001f : 0.1f;
  for (int i = 0; i < 1600; i++) buf[i] = loud * sinf((float)(self->_fakeFrame * 1600 + i) * 2 * (float)M_PI * 220 / 48000);
  CMBlockBufferCreateWithMemoryBlock(NULL, NULL, sizeof buf, NULL, NULL, 0, sizeof buf, kCMBlockBufferAssureMemoryNowFlag, &bb);
  CMBlockBufferReplaceDataBytes(buf, bb, 0, sizeof buf);
  CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, bb, fmt, 1600, pts, NULL, &sb);
  if (sb) { [self takeMic:sb]; CFRelease(sb); }
  if (bb) CFRelease(bb);
  if (fmt) CFRelease(fmt);
}

// ---- control (on _q) ----

- (void)start:(NSDictionary *)cfg {
  _cfg = cfg; _error = @""; _state = RecStarting; _based = NO; _paused = NO; _finalSeconds = 0;
  _skipped = kCMTimeZero;
  _resumeAt = _lastVideo = _lastSys = _lastMic = _lastCam = kCMTimeInvalid;
  _writer = _camWriter = nil; _video = _sys = _mic = _cam = nil;
  _windowId = 0; _pointerTick = 0; _fakeKey = 0; _wasDown = _ownClick = NO; _fakeFrame = 0; _heard = NO; _loudAt = 0; _loud = [NSMutableData new]; _fresh = NO;
  _ax = _bx = 0.5; _ay = _by = 0.55; _a = _b = 0; _press = NO;
  BSReplayForget();
  if ([cfg[@"synthetic"] boolValue]) [self openFake]; else [self openStream];
}

- (void)pause {
  if (_state != RecRunning || _paused) return;
  _pauseAt = HostNow(); _paused = YES;
}

- (void)resume {
  if (_state != RecRunning || !_paused) return;
  _resumeAt = HostNow();
  _skipped = CMTimeAdd(_skipped, CMTimeSubtract(_resumeAt, _pauseAt));
  _paused = NO;
  CMTime t; // a still screen sends no new frame, so restart from the one we hold
  if (_held && [self map:_resumeAt to:&t]) [self putFrame:_held at:t];
}

- (void)finishAs:(RecState)end {
  if (_state == RecStopping) return;
  double secs = [self seconds];
  if (_held) { // hold the last frame to the true end
    CMTime t = CMTimeMakeWithSeconds(secs, 60000);
    [self putFrame:_held at:t];
  }
  _state = RecStopping;
  [self teardown];
  CMTime endT = CMTimeMakeWithSeconds(secs, 60000);
  [_video markAsFinished]; [_sys markAsFinished]; [_mic markAsFinished];
  dispatch_group_t g = dispatch_group_create();
  dispatch_group_enter(g);
  [_writer endSessionAtSourceTime:endT];
  [_writer finishWritingWithCompletionHandler:^{ dispatch_group_leave(g); }];
  if (_camWriter) {
    dispatch_group_enter(g);
    [_cam markAsFinished];
    [_camWriter endSessionAtSourceTime:endT];
    [_camWriter finishWritingWithCompletionHandler:^{ dispatch_group_leave(g); }];
  }
  dispatch_group_notify(g, _q, ^{
    self->_finalSeconds = secs;
    if (self->_writer.status == AVAssetWriterStatusCompleted) self->_state = end;
    else { self->_error = self->_writer.error.localizedDescription ?: @"could not finish the file"; self->_state = RecFailed; }
  });
}
@end

static BSRecorder *Rec(void) {
  static BSRecorder *r; static dispatch_once_t once;
  dispatch_once(&once, ^{ r = [BSRecorder new]; });
  return r;
}

int32_t bs_rec_start(const uint8_t *json, size_t n) {
  NSMutableDictionary *cfg = [BSJson(json, n) mutableCopy];
  if (![cfg isKindOfClass:NSDictionary.class] || ![cfg[@"dir"] length]) return -1;
  if ([cfg[@"synthetic"] boolValue] && [cfg[@"keys"] boolValue]) cfg[@"layout"] = BSKeyLayout();
  BSRecorder *r = Rec();
  __block int32_t rc = 0;
  dispatch_sync(r->_q, ^{
    if (r->_state == RecStarting || r->_state == RecRunning || r->_state == RecStopping) { rc = -2; return; }
    [r start:cfg];
  });
  return rc;
}
static BOOL Busy(BSRecorder *r) { return r->_state == RecStarting || r->_state == RecRunning || r->_state == RecStopping; }
void bs_rec_warm(const uint8_t *uid, size_t n) {
  BSRecorder *r = Rec(); NSString *u = BSStr(uid, n);
  dispatch_sync(r->_q, ^{ if (!Busy(r)) [r openCamera:u]; });
}
void bs_rec_cool(void) { BSRecorder *r = Rec(); dispatch_sync(r->_q, ^{ if (!Busy(r)) [r teardown]; }); }
void bs_rec_pause(void) { BSRecorder *r = Rec(); dispatch_sync(r->_q, ^{ [r pause]; }); }
void bs_rec_resume(void) { BSRecorder *r = Rec(); dispatch_sync(r->_q, ^{ [r resume]; }); }
void bs_rec_stop(void) {
  BSRecorder *r = Rec();
  dispatch_sync(r->_q, ^{
    if (r->_state == RecStarting) { [r teardown]; r->_error = @"Stopped before the first frame arrived."; r->_state = RecFailed; }
    else if (r->_state == RecRunning) [r finishAs:RecDone];
  });
}
double bs_rec_mouse(double x, double y, uint32_t click) {
  BSRecorder *r = Rec();
  __block double took;
  dispatch_sync(r->_q, ^{ took = [r leadTo:CGPointMake(x, y) click:click != 0]; });
  return took;
}
size_t bs_rec_loudness(double end, float *out, size_t cap) {
  BSRecorder *r = Rec();
  __block size_t n = 0;
  dispatch_sync(r->_q, ^{
    size_t have = r->_loud.length / sizeof(float), stop = end > 0 ? (size_t)(end / LOUD_STEP) : 0;
    if (!have) return; // no microphone
    n = MIN(cap, stop);
    const float *all = r->_loud.bytes;
    for (size_t i = 0; i < n; i++) { size_t at = stop - n + i; out[i] = at < have ? all[at] : 0; }
  });
  return n;
}
size_t bs_rec_status(uint8_t *out, size_t cap) {
  @autoreleasepool {
    BSRecorder *r = Rec();
    __block NSDictionary *d;
    dispatch_sync(r->_q, ^{
      NSArray *names = @[@"idle", @"starting", @"recording", @"paused", @"stopping", @"done", @"failed"];
      RecState s = r->_state == RecRunning && r->_paused ? RecPaused : r->_state;
      d = @{@"state": names[s], @"seconds": @([r seconds]), @"error": r->_error, @"width": @(r->_w), @"height": @(r->_h),
            @"camera": r->_camWriter ? @YES : @NO,
            @"mic": r->_mic ? @YES : @NO, @"heard": r->_heard ? @YES : @NO, @"quiet": @(MAX(0, [r seconds] - r->_loudAt))};
    });
    return BSOutJson(d, out, cap);
  }
}

// ---- permissions and sources ----

uint32_t bs_perm(uint32_t kind) {
  if (kind == 0) return CGPreflightScreenCaptureAccess() ? 1 : 0;
  if (kind == 3) return CGPreflightListenEventAccess() ? 1 : 0;
  AVAuthorizationStatus s = [AVCaptureDevice authorizationStatusForMediaType:kind == 1 ? AVMediaTypeAudio : AVMediaTypeVideo];
  return s == AVAuthorizationStatusAuthorized ? 1 : s == AVAuthorizationStatusNotDetermined ? 0 : 2;
}
void bs_perm_request(uint32_t kind) {
  if (kind == 0) { CGRequestScreenCaptureAccess(); return; }
  if (kind == 3) { CGRequestListenEventAccess(); return; }
  if (kind == 4) { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"]]; return; }
  [AVCaptureDevice requestAccessForMediaType:kind == 1 ? AVMediaTypeAudio : AVMediaTypeVideo completionHandler:^(BOOL ok) {}];
}

static NSDictionary *g_sources;
static NSObject *SrcLock(void) { static NSObject *o; static dispatch_once_t t; dispatch_once(&t, ^{ o = [NSObject new]; }); return o; }

void bs_sources_refresh(void) {
  @synchronized(SrcLock()) { g_sources = nil; }
  NSMutableArray *cams = [NSMutableArray new];
  AVCaptureDeviceDiscoverySession *ds = [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:@[AVCaptureDeviceTypeBuiltInWideAngleCamera, AVCaptureDeviceTypeExternal, AVCaptureDeviceTypeContinuityCamera] mediaType:AVMediaTypeVideo position:AVCaptureDevicePositionUnspecified];
  for (AVCaptureDevice *d in ds.devices) [cams addObject:@{@"id": d.uniqueID, @"name": d.localizedName}];
  if (!CGPreflightScreenCaptureAccess()) {
    @synchronized(SrcLock()) { g_sources = @{@"displays": @[], @"windows": @[], @"cameras": cams, @"error": @"Screen Recording permission is off."}; }
    return;
  }
  [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *c, NSError *e) {
    NSMutableArray *ds = [NSMutableArray new], *ws = [NSMutableArray new];
    int i = 1;
    for (SCDisplay *d in c.displays) [ds addObject:@{@"id": @(d.displayID), @"name": [NSString stringWithFormat:@"Display %d", i++], @"w": @(d.width), @"h": @(d.height)}];
    for (SCWindow *w in c.windows) {
      if (w.windowLayer != 0 || w.frame.size.width < 200 || w.frame.size.height < 150 || w.owningApplication.processID == getpid()) continue;
      NSString *app = w.owningApplication.applicationName ?: @"";
      if (!app.length) continue;
      [ws addObject:@{@"id": @(w.windowID), @"name": app, @"title": w.title ?: @"", @"w": @((int)w.frame.size.width), @"h": @((int)w.frame.size.height)}];
      if (ws.count == 40) break;
    }
    @synchronized(SrcLock()) { g_sources = @{@"displays": ds, @"windows": ws, @"cameras": cams, @"error": e.localizedDescription ?: @""}; }
  }];
}
size_t bs_sources(uint8_t *out, size_t cap) {
  NSDictionary *s;
  @synchronized(SrcLock()) { s = g_sources; }
  return s ? BSOutJson(s, out, cap) : 0;
}
