#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One crossfade in flight: a second, transient AVPlayer playing the
/// incoming track, ramped in against the primary AVQueuePlayer being ramped
/// out — mirrors sound_engine's Android CrossfadeSession.java, including the
/// fidelity it trades away. See CrossfadeSession.m for the full reasoning.
@interface CrossfadeSession : NSObject

/// [item] should already be a fresh, independent player item — never one
/// already attached to [primary]'s own queue — and, for a clipped source,
/// already carrying its own [AVPlayerItem forwardPlaybackEndTime] and a seek
/// to its clip's start applied. Building that item correctly is
/// AudioPlayer's job, since it alone knows whether the target is a
/// ClippingAudioSource; this class only ever plays what it's handed.
- (instancetype)initWithPrimary:(AVQueuePlayer *)primary
                      playerItem:(AVPlayerItem *)item
                      targetIndex:(int)targetIndex
                      durationMs:(long long)durationMs
                  fadeElapsedMs:(long long)fadeElapsedMs
                      baseVolume:(float)baseVolume;

/// Told once, if [item] fails before this session promotes it — never for any
/// other reason a session ends. The incoming item is a *second* connection to
/// whatever address the primary's own queue already holds, and for an address
/// that is single-use or session-bound that duplicate connection is exactly
/// what a service can refuse. AudioPlayer is the one that knows what recovery
/// means here — dropping its reference to this session and letting the
/// primary's own, separately-buffered copy carry on via the ordinary gapless
/// path — so this only reports the failure rather than acting on it.
@property(nonatomic, copy, nullable) void (^onFailed)(void);

/// Tells this session the primary's own reported index just changed,
/// however it changed — a natural gapless advance or a manual seek that
/// happened to land on the same place. Returns YES once this was the fade's
/// own target and the session has finished itself; the caller should drop
/// its reference either way once YES comes back.
- (BOOL)notifyPrimaryIndex:(int)index;

/// Drops this fade without promoting it — a fresh load or a manual seek has
/// no clean meaning for a track that hasn't taken over yet.
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
