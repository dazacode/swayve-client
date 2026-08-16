#import "IndexedAudioSource.h"
#import "LoadControl.h"
#import <AVFoundation/AVFoundation.h>
#if TARGET_OS_OSX
#import <FlutterMacOS/FlutterMacOS.h>
#else
#import <Flutter/Flutter.h>
#endif

@interface UriAudioSource : IndexedAudioSource

@property (readonly, nonatomic) NSString *uri;

- (instancetype)initWithId:(NSString *)sid uri:(NSString *)uri loadControl:(LoadControl *)loadControl headers:(NSDictionary *)headers options:(NSDictionary *)options;

// Was private to this class's own .m file upstream — building a second,
// independent player item for the same URI is exactly what CrossfadeSession
// needs, and this is the one method that already knows how (headers,
// streaming knobs, the iOS 16 user-agent special case, all of it). See
// AudioPlayer.m's crossfadeToIndex:durationMs:positionMs:.
- (IndexedPlayerItem *)createPlayerItem:(NSString *)uri;

@end
