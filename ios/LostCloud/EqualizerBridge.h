#import <AVFoundation/AVFoundation.h>

void LCSetEqualizer(int bass, int lowMid, int mid, int highMid, int treble);
AVAudioMix * _Nullable LCMakeAudioMix(AVAssetTrack * _Nonnull track);
