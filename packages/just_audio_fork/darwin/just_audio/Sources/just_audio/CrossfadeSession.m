#import "./include/just_audio/CrossfadeSession.h"

static const NSTimeInterval kTickInterval = 0.05; // 50ms — see class comment.
static const NSTimeInterval kSafetyTimeoutSeconds = 3.0;

@interface CrossfadeSession () {
    AVQueuePlayer *_primary;
    AVPlayer *_incoming;
    NSTimer *_timer;
    int _targetIndex;
    NSTimeInterval _durationSeconds;
    float _baseVolume;
    CFAbsoluteTime _startTime;
    BOOL _finished;
    BOOL _rampDone;
}
@end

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
/// AVQueuePlayer has no seekTo(index, position) the way ExoPlayer does —
/// Android's CrossfadeSession forces a handoff with exactly that once its
/// ramp finishes; there is no equivalent primitive here. So this class trusts
/// the primary's own gapless advance (already in flight the entire time this
/// fade has been running, since the primary is never paused) to reach the
/// target on its own — notifyPrimaryIndex: is what actually ends a normal
/// fade — and only forces itself closed after a generous safety timeout, on
/// the theory that a primary stuck for multiple seconds past its own fade
/// window is not going to arrive at all.
@implementation CrossfadeSession

- (instancetype)initWithPrimary:(AVQueuePlayer *)primary
                      playerItem:(AVPlayerItem *)item
                     targetIndex:(int)targetIndex
                      durationMs:(long long)durationMs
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
    _startTime = CFAbsoluteTimeGetCurrent();
    _finished = NO;
    _rampDone = NO;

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

- (BOOL)notifyPrimaryIndex:(int)index {
    if (_finished || index != _targetIndex) return NO;
    [self finish];
    return YES;
}

- (void)onTick {
    if (_finished) return;
    const NSTimeInterval elapsed = CFAbsoluteTimeGetCurrent() - _startTime;
    const double t = _durationSeconds > 0 ? MIN(1.0, elapsed / _durationSeconds) : 1.0;
    // Equal-power rather than linear: a straight-line crossfade dips in
    // perceived loudness at the midpoint, because two signals at 0.5 gain
    // each don't sum to one signal at full gain.
    const float outGain = (float)cos(t * M_PI_2);
    const float inGain = (float)sin(t * M_PI_2);
    _primary.volume = _baseVolume * outGain;
    _incoming.volume = inGain;

    if (t >= 1.0) {
        _rampDone = YES;
        if (elapsed > _durationSeconds + kSafetyTimeoutSeconds) {
            // The primary's own gapless advance should have reached the
            // target well before now — see notifyPrimaryIndex:. Give up
            // rather than leave two players live indefinitely.
            [self finish];
        }
    }
}

- (void)finish {
    if (_finished) return;
    _finished = YES;
    [_timer invalidate];
    _timer = nil;
    _primary.volume = _baseVolume;
    [_incoming pause];
    _incoming = nil;
}

- (void)cancel {
    [self finish];
}

@end
