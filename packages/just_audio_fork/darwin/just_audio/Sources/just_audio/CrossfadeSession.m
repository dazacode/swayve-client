#import "./include/just_audio/CrossfadeSession.h"

static const NSTimeInterval kTickInterval = 1.0 / 60.0;

@interface CrossfadeSession () {
    AVQueuePlayer *_primary;
    AVPlayer *_incoming;
    AVPlayerItem *_incomingItem;
    NSTimer *_timer;
    int _targetIndex;
    NSTimeInterval _durationSeconds;
    float _baseVolume;
    CFAbsoluteTime _startTime;
    BOOL _finished;
    BOOL _rampDone;
    BOOL _observingIncomingItem;
    BOOL _readinessChecked;
    BOOL _incomingEverReady;
    CMTime _lastIncomingPosition;
    CFAbsoluteTime _lastIncomingProgressTime;
}
@end

static void *kCrossfadeIncomingStatusContext = &kCrossfadeIncomingStatusContext;

// How long the incoming item is allowed to sit at the same playback position
// once it has reached AVPlayerItemStatusReadyToPlay before this gives up on
// it. Reaching "ready" only proves the asset's moov atom and an opening
// chunk arrived — a duplicate connection to a single-use, signed address
// (YouTube's googlevideo URLs, notably) can pass that and then have every
// request after it throttled or refused, which looks like a player that
// never advances rather than one that errors.
static const NSTimeInterval kIncomingStallTimeout = 0.6;

/// Ramped on an NSTimer tick rather than a sample-accurate audio callback —
/// nothing in the public AVFoundation API hands this plugin a per-buffer hook
/// to ramp gain from, so a tick every twentieth of a second is the natural
/// fit: well under what a listener can hear as a step, and everything here
/// already runs on the same run loop AVPlayer's own KVO callbacks do.
///
/// Deliberately outside any equaliser tap this plugin's Dart side might have
/// attached — the incoming AVPlayerItem here was never handed to it, so
/// there is nothing to route around. See sound_engine.dart's own doc comment
/// for the fidelity that trades away: the incoming track plays flat for the
/// length of the fade. Mixing itself needs nothing from this class beyond
/// that: iOS mixes multiple concurrent in-process AVPlayers automatically,
/// the same way it mixes a notification sound over music from another app.
///
/// The primary is kept playing during the fade, but it is still possible for
/// queue advancement to lag behind the ramp. Once the ramp reaches its end we
/// explicitly advance the queue; otherwise the secondary player can continue
/// past the handoff and leave two tracks audible at once.
@implementation CrossfadeSession

- (instancetype)initWithPrimary:(AVQueuePlayer *)primary
                      playerItem:(AVPlayerItem *)item
                      targetIndex:(int)targetIndex
                      durationMs:(long long)durationMs
                  fadeElapsedMs:(long long)fadeElapsedMs
                      baseVolume:(float)baseVolume {
    self = [super init];
    if (!self) return nil;
    _primary = primary;
    _targetIndex = targetIndex;
    _durationSeconds = durationMs / 1000.0;
    // Read once, up front: chasing a live change to the user's volume slider
    // mid-fade would need its own coordination, and a crossfade is short
    // enough that the setting cannot plausibly move under it.
    _baseVolume = baseVolume;
    _startTime = CFAbsoluteTimeGetCurrent() - MAX(0, fadeElapsedMs) / 1000.0;
    _finished = NO;
    _rampDone = NO;

    _incomingItem = item;
    [_incomingItem addObserver:self
                     forKeyPath:@"status"
                        options:NSKeyValueObservingOptionNew
                        context:kCrossfadeIncomingStatusContext];
    _observingIncomingItem = YES;

    _incoming = [AVPlayer playerWithPlayerItem:item];
    _incoming.volume = 0.0f;
    [_incoming play];

    __weak __typeof__(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:kTickInterval
                                              repeats:YES
                                                block:^(NSTimer *timer) {
        [weakSelf onTick];
    }];
    return self;
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                       ofObject:(id)object
                         change:(NSDictionary<NSString *, id> *)change
                        context:(void *)context {
    if (context != kCrossfadeIncomingStatusContext) return;
    if (((AVPlayerItem *)object).status != AVPlayerItemStatusFailed) return;
    // The incoming item is a *second* connection to whatever address the
    // primary's own queue already holds — for an address that is single-use
    // or session-bound (YouTube's signed googlevideo URLs, notably) that
    // duplicate connection is exactly what a service can refuse. Left
    // unhandled, onTick has no idea this happened: it ramps toward a player
    // producing nothing (silence), and forceHandoff would advance the primary
    // regardless. Aborting here instead means the ordinary gapless advance —
    // the path that already works for this exact track outside a fade — is
    // what the queue falls back on.
    [self abort];
}

- (void)abort {
    if (_finished) return;
    [self finish];
    if (self.onFailed) self.onFailed();
}

- (BOOL)notifyPrimaryIndex:(int)index {
    if (_finished || index != _targetIndex) return NO;
    [self syncPrimaryToIncomingPosition];
    [self finish];
    return YES;
}

/// Lands the primary's own copy of the target track at wherever the
/// incoming player actually reached, rather than at its own beginning.
///
/// The primary's copy was never played — only preloaded — so left alone it
/// starts a handoff from position zero regardless of how much of the track
/// the audience already heard blended in during the fade. That isn't a
/// glitch, it's a second, audible take of the same intro. Called from both
/// ways this session can end successfully: the primary's own natural
/// advance winning the race against the ramp (above), and onTick forcing
/// the handoff itself — both hand the primary a track it hasn't actually
/// started.
- (void)syncPrimaryToIncomingPosition {
    CMTime position = _incoming.currentTime;
    if (!CMTIME_IS_VALID(position) || CMTimeCompare(position, kCMTimeZero) <= 0) return;
    if (_primary.currentItem == nil) return;
    [_primary.currentItem seekToTime:position
                     toleranceBefore:kCMTimeZero
                      toleranceAfter:kCMTimeZero
                   completionHandler:nil];
}

- (void)onTick {
    if (_finished) return;
    const NSTimeInterval elapsed = CFAbsoluteTimeGetCurrent() - _startTime;
    const double t = _durationSeconds > 0 ? MIN(1.0, elapsed / _durationSeconds) : 1.0;

    // A stream that can't tolerate the crossfade's duplicate connection
    // doesn't necessarily *fail* — the KVO above only fires for a hard
    // refusal. Just as often the second connection is simply throttled: it
    // never fails, it just never buffers, and ramping volume toward it
    // regardless is how a fade goes silent rather than failing loudly. If it
    // isn't even ready by the fade's own midpoint, it isn't going to make it
    // — better to abort now, while the primary is still audible, than ride
    // the ramp all the way to a stream that was never going to arrive.
    if (!_readinessChecked && t >= 0.5) {
        _readinessChecked = YES;
        if (_incomingItem.status != AVPlayerItemStatusReadyToPlay) {
            [self abort];
            return;
        }
    }

    // Reaching AVPlayerItemStatusReadyToPlay only proves the opening chunk
    // arrived — a throttled duplicate connection can pass that check and
    // then never deliver another byte, which the status alone can't see.
    // Watched every tick, not once, because the stall can start at any point
    // in the fade, not just before the midpoint check above.
    if (_incomingItem.status == AVPlayerItemStatusReadyToPlay) {
        const CMTime position = _incoming.currentTime;
        const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (!_incomingEverReady) {
            _incomingEverReady = YES;
            _lastIncomingPosition = position;
            _lastIncomingProgressTime = now;
        } else if (CMTimeCompare(position, _lastIncomingPosition) != 0) {
            _lastIncomingPosition = position;
            _lastIncomingProgressTime = now;
        } else if (now - _lastIncomingProgressTime > kIncomingStallTimeout) {
            [self abort];
            return;
        }
    }

    // Equal-power rather than linear: a straight-line crossfade dips in
    // perceived loudness at the midpoint, because two signals at 0.5 gain
    // each don't sum to one signal at full gain.
    const float outGain = (float)cos(t * M_PI_2);
    const float inGain = (float)sin(t * M_PI_2);
    _primary.volume = _baseVolume * outGain;
    _incoming.volume = inGain;

    if (t >= 1.0) {
        _rampDone = YES;
        if (_primary.currentItem != nil) {
            [_primary advanceToNextItem];
            [self syncPrimaryToIncomingPosition];
        }
        [self finish];
    }
}

- (void)finish {
    if (_finished) return;
    _finished = YES;
    [_timer invalidate];
    _timer = nil;
    if (_observingIncomingItem) {
        [_incomingItem removeObserver:self forKeyPath:@"status" context:kCrossfadeIncomingStatusContext];
        _observingIncomingItem = NO;
    }
    _incomingItem = nil;
    _primary.volume = _baseVolume;
    [_incoming pause];
    _incoming = nil;
}

- (void)cancel {
    [self finish];
}

@end
