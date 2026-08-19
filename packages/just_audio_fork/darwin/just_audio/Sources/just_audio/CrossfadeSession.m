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
    BOOL _incomingEverReady;
    CMTime _lastIncomingPosition;
    CFAbsoluteTime _lastIncomingProgressTime;
    // Set the first time the incoming item's position is observed to have
    // actually moved — proof it is decoding, not just that it accepted the
    // connection. NAN until then.
    CFAbsoluteTime _firstProgressTime;
    // Set once _firstProgressTime has held for kHealthConfirmInterval — the
    // moment this session starts actually moving either player's volume.
    // NAN until then.
    CFAbsoluteTime _rampStartTime;
    // Whether this session is currently ramping the primary back up after an
    // abort.
    BOOL _recovering;
    CFAbsoluteTime _recoveryStartTime;
    float _recoveryStartVolume;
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

// How long the incoming item must show continuous forward progress before
// this session trusts it enough to start audibly ramping the primary down.
// Without this, a connection that trickles just enough to dodge
// kIncomingStallTimeout still drags the primary down to near silence on a
// fixed clock while nothing is actually coming in — this is the fix for
// that: the primary stays at full volume until there's real proof, so a
// stream that never arrives costs nothing but silence that was already
// there.
static const NSTimeInterval kHealthConfirmInterval = 0.15;

// How long the primary takes to ramp back to full volume after an abort,
// once the fade already had it partway down when the incoming stream was
// given up on. Replaces an instant volume snap, which is audible as a pop
// precisely because the whole point of this class is that volume changes
// here are supposed to be heard as a fade, not a jump.
static const NSTimeInterval kRecoveryRampInterval = 0.2;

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
    // Negative fadeElapsedMs means "don't start the audible ramp for this
    // many more ms" — arming this session ahead of when the ramp should
    // actually begin, so the incoming player has time to become ready and
    // healthy while muted, rather than racing that readiness against the
    // ramp itself. No longer clamped to zero: a future _startTime is exactly
    // what an early arm needs.
    _startTime = CFAbsoluteTimeGetCurrent() - fadeElapsedMs / 1000.0;
    _finished = NO;
    _rampDone = NO;
    _firstProgressTime = NAN;
    _rampStartTime = NAN;
    _recovering = NO;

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

// Drops the fade because the incoming item itself failed, ramping the
// primary back to full volume rather than leaving it ramped down toward a
// track that isn't actually going to play — or snapping it back in one step,
// which is exactly as audible as the ramp down it undoes.
- (void)abort {
    if (_finished || _recovering) return;
    _recovering = YES;
    _recoveryStartTime = CFAbsoluteTimeGetCurrent();
    _recoveryStartVolume = _primary.volume;
    _incoming.volume = 0.0f;
}

- (BOOL)notifyPrimaryIndex:(int)index {
    // _recovering means this session already gave up on the incoming item —
    // its position is no longer trustworthy to sync the primary against,
    // even if the primary's own advance happens to land on the same index
    // while the recovery ramp is still running.
    if (_finished || _recovering || index != _targetIndex) return NO;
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
    const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    if (_recovering) {
        const double recoveryT = kRecoveryRampInterval > 0
            ? MIN(1.0, (now - _recoveryStartTime) / kRecoveryRampInterval)
            : 1.0;
        _primary.volume = _recoveryStartVolume + (_baseVolume - _recoveryStartVolume) * (float)recoveryT;
        if (recoveryT >= 1.0) {
            [self finish];
            if (self.onFailed) self.onFailed();
        }
        return;
    }

    // Reaching AVPlayerItemStatusReadyToPlay only proves the opening chunk
    // arrived — a throttled duplicate connection can pass that check and
    // then never deliver another byte, which the status alone can't see.
    // Watched every tick so a stall is caught whether it starts before or
    // after this session has started ramping the primary down.
    if (_incomingItem.status == AVPlayerItemStatusReadyToPlay) {
        const CMTime position = _incoming.currentTime;
        if (!_incomingEverReady) {
            _incomingEverReady = YES;
            _lastIncomingPosition = position;
            _lastIncomingProgressTime = now;
        } else if (CMTimeCompare(position, _lastIncomingPosition) != 0) {
            _lastIncomingPosition = position;
            _lastIncomingProgressTime = now;
            if (isnan(_firstProgressTime)) _firstProgressTime = now;
        } else if (now - _lastIncomingProgressTime > kIncomingStallTimeout) {
            [self abort];
            return;
        }
    }

    const BOOL healthy = !isnan(_firstProgressTime)
        && (now - _firstProgressTime) >= kHealthConfirmInterval;

    if (!healthy) {
        // Nothing has proven itself yet — hold the primary at full volume
        // rather than ramping it down on a fixed clock toward a stream that
        // might never arrive. Once this session's whole window has passed
        // without that proof, there's no time left to fade audibly anyway:
        // abort and let the ordinary gapless advance, which never depended
        // on this second connection, take over instead.
        if (now - _startTime >= _durationSeconds) {
            [self abort];
        }
        return;
    }

    if (now < _startTime) {
        // Healthy and warmed up already, but arrived early — this session was
        // armed [PlayerController.crossfadePrepareLead] ahead of when the
        // audible ramp should actually start. Hold both players exactly where
        // they already are rather than beginning the fade before its intended
        // window, and check back next tick.
        return;
    }

    if (isnan(_rampStartTime)) _rampStartTime = now;

    // Runs over whatever time is left until this session's original
    // deadline, not the full configured duration — confirming health itself
    // eats into the window, and a fast fade over what's left reaches the
    // same handoff point rather than running long past it.
    const NSTimeInterval rampBudget = MAX(0.05, (_startTime + _durationSeconds) - _rampStartTime);
    const double t = MIN(1.0, (now - _rampStartTime) / rampBudget);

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
