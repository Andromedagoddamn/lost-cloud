#import "EqualizerBridge.h"
#import <MediaToolbox/MediaToolbox.h>
#include <stdatomic.h>
#include "EqualizerDSP.h"
#include "PlaybackLevel.h"

@implementation LCPlaybackMeter {
    @public LCLevelSample _sample;
    @private LCLevelHold _hold;
}
- (float)takeLevel { return LCTakeLevel(&_sample, &_hold, NSProcessInfo.processInfo.systemUptime); }
@end

// One player in the app. A single atomic read gives every render block a
// consistent preset without locking or touching Swift or Objective-C objects.
// Initialized to flat 0 dB across all 5 bands: (12 << 0) | ... | (12 << 20).
static _Atomic(uint32_t) preset = 0x00C6318Cu;
void LCSetEqualizer(int bass, int lowMid, int mid, int highMid, int treble) {
    const int gains[] = {bass, lowMid, mid, highMid, treble};
    uint32_t packed = 0;
    for (int i = 0; i < LCBands; ++i)
        packed |= (uint32_t)(MAX(-12, MIN(12, gains[i])) + 12) << (5*i);
    atomic_store(&preset, packed);
}

typedef struct {
    CFTypeRef meterOwner;
    LCLevelSample *level;
    LCFilter filter;
    unsigned bytes;
} TapState;

static void tapInit(MTAudioProcessingTapRef tap, void *client, void **storage) {
    TapState *s = calloc(1, sizeof(TapState));
    *storage = s;
    if (!s) return;
    // The tap can outlive the deck. Keep the owner alive until tapFinalize,
    // with just a C pointer in the real-time processing path.
    s->meterOwner = CFRetain(client);
    LCPlaybackMeter *meter = (__bridge LCPlaybackMeter *)client;
    s->level = &meter->_sample;
}
static void tapFinalize(MTAudioProcessingTapRef tap) {
    TapState *s = MTAudioProcessingTapGetStorage(tap);
    if (!s) return;
    CFRelease(s->meterOwner);
    free(s);
}
static void tapPrepare(MTAudioProcessingTapRef tap, CMItemCount frames,
                       const AudioStreamBasicDescription *format) {
    TapState *s = MTAudioProcessingTapGetStorage(tap);
    if (!s) return;
    memset(&s->filter, 0, sizeof(s->filter));
    s->bytes = 0;
    if (format->mFormatID != kAudioFormatLinearPCM || format->mSampleRate < 8000 ||
        format->mChannelsPerFrame > LCChannels) return;
    if ((format->mFormatFlags & kAudioFormatFlagIsFloat) && format->mBitsPerChannel == 32)
        s->bytes = 4;
    else if ((format->mFormatFlags & kAudioFormatFlagIsSignedInteger) && format->mBitsPerChannel == 16)
        s->bytes = 2;
    s->filter.rate = format->mSampleRate;
    s->filter.setting = UINT32_MAX;
}
static void tapProcess(MTAudioProcessingTapRef tap, CMItemCount count,
                       MTAudioProcessingTapFlags flags, AudioBufferList *buffers,
                       CMItemCount *written, MTAudioProcessingTapFlags *outFlags) {
    *written = 0;
    if (MTAudioProcessingTapGetSourceAudio(tap, count, buffers, outFlags, NULL, written) != noErr) {
        *written = 0;
        return;
    }
    TapState *s = MTAudioProcessingTapGetStorage(tap);
    if (!s || !s->bytes || *written <= 0) return;
    LCFilter *f = &s->filter;
    if ((flags | *outFlags) & kMTAudioProcessingTapFlag_StartOfStream)
        memset(f->delay, 0, sizeof(f->delay));
    LCConfigure(f, atomic_load(&preset));
    int measure = LCNeedsLevel(s->level);
    int bypass = LCIsBypassed(f);
    if (bypass && !measure) return;
    unsigned channels = 0;
    for (unsigned b = 0; b < buffers->mNumberBuffers; ++b) {
        AudioBuffer buf = buffers->mBuffers[b];
        channels += buf.mNumberChannels;
        if (!buf.mData || channels > LCChannels ||
            buf.mDataByteSize < *written * buf.mNumberChannels * s->bytes) return;
    }
    if (measure && channels) {
        float power = 0;
        for (unsigned b = 0; b < buffers->mNumberBuffers; ++b) {
            AudioBuffer buf = buffers->mBuffers[b];
            power += buf.mNumberChannels * LCMeanPower(buf.mData, (size_t)*written, buf.mNumberChannels, s->bytes);
        }
        LCPublishPower(s->level, power / channels);
    }
    if (bypass) return;
    // Fast SIMD paths for standard stereo float32 (planar or interleaved)
    if (s->bytes == 4 && channels == 2) {
        if (buffers->mNumberBuffers == 2 &&
            buffers->mBuffers[0].mNumberChannels == 1 &&
            buffers->mBuffers[1].mNumberChannels == 1) {
            LCProcessStereoPlanarFloat(f, (float *)buffers->mBuffers[0].mData,
                                       (float *)buffers->mBuffers[1].mData, (size_t)*written);
            return;
        }
        if (buffers->mNumberBuffers == 1 && buffers->mBuffers[0].mNumberChannels == 2) {
            LCProcessStereoInterleavedFloat(f, (float *)buffers->mBuffers[0].mData, (size_t)*written);
            return;
        }
    }
    for (CMItemCount i = 0; i < *written; ++i) {
        LCStep(f);
        unsigned channel = 0;
        for (unsigned b = 0; b < buffers->mNumberBuffers; ++b) {
            AudioBuffer buf = buffers->mBuffers[b];
            for (unsigned c = 0; c < buf.mNumberChannels; ++c, ++channel) {
                size_t j = i * buf.mNumberChannels + c;
                if (s->bytes == 4) {
                    float *p = buf.mData;
                    p[j] = LCSample(f, channel, p[j]);
                } else {
                    int16_t *p = buf.mData;
                    p[j] = (int16_t)lrintf(32767 * LCSample(f, channel, p[j] / 32768.f));
                }
            }
        }
    }
}

AVAudioMix *LCMakeAudioMix(AVAssetTrack *track, LCPlaybackMeter *meter) {
    MTAudioProcessingTapCallbacks callbacks;
    memset(&callbacks, 0, sizeof(callbacks));
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.clientInfo = (__bridge void *)meter;
    callbacks.init = tapInit;
    callbacks.finalize = tapFinalize;
    callbacks.prepare = tapPrepare;
    callbacks.unprepare = NULL;
    callbacks.process = tapProcess;
    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
        kMTAudioProcessingTapCreationFlag_PreEffects, &tap) != noErr) return nil;
    AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    input.audioTapProcessor = tap;
    CFRelease(tap);
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[input];
    return mix;
}
