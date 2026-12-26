#import <AVFoundation/AVFoundation.h>

@interface LCPlaybackMeter : NSObject
- (float)takeLevel;
@end

void LCSetEqualizer(int bass, int lowMid, int mid, int highMid, int treble);
AVAudioMix * _Nullable LCMakeAudioMix(AVAssetTrack * _Nonnull track, LCPlaybackMeter * _Nonnull meter);
