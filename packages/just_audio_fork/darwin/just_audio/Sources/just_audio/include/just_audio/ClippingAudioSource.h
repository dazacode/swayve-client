#import "AudioSource.h"
#import "UriAudioSource.h"
#import <AVFoundation/AVFoundation.h>
#if TARGET_OS_OSX
#import <FlutterMacOS/FlutterMacOS.h>
#else
#import <Flutter/Flutter.h>
#endif

@interface ClippingAudioSource : IndexedAudioSource

@property (readonly, nonatomic) UriAudioSource* audioSource;
// Exposed for CrossfadeSession, which needs the clip's own boundaries to
// build a second, independent player item correctly clipped to the same
// range — see AudioPlayer.m's crossfadeToIndex:durationMs:positionMs:.
@property (readonly, nonatomic) CMTime start;
@property (readonly, nonatomic) CMTime end;

- (instancetype)initWithId:(NSString *)sid audioSource:(UriAudioSource *)audioSource start:(NSNumber *)start end:(NSNumber *)end;

@end
