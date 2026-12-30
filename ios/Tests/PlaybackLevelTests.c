#include "../LostCloud/PlaybackLevel.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    LCLevelSample a = 0, b = 0;
    LCLevelHold hold = {0};
    assert(atomic_is_lock_free(&a));
    assert(!LCNeedsLevel(&a) && LCTakeLevel(&a, &hold, 1) == 0);
    assert(LCNeedsLevel(&a) && !LCNeedsLevel(&b));
    const float stereo[] = {0.5f, -0.5f, -0.5f, 0.5f};
    const int16_t mono[] = {16384, -16384};
    float power = LCMeanPower(stereo, 2, 2, 4);
    assert(power == 0.25f && LCMeanPower(mono, 2, 1, 2) == power);
    // At 257 frames the stride becomes two. Include the last frame and both channels.
    float longStereo[257 * 2] = {0};
    for (int i = 1; i < 257; i += 2) longStereo[2*i] = 1.f;
    longStereo[2*256+1] = -0.5f;
    assert(LCMeanPower(longStereo, 256, 2, 4) == 0.25f);
    assert(LCMeanPower(longStereo, 257, 2, 4) == 0.25f / (129 * 2));
    LCPublishPower(&a, power);
    assert(!LCNeedsLevel(&a) && !LCNeedsLevel(&b));
    assert(fabsf(LCTakeLevel(&a, &hold, 1) - 0.5f) < 0.00002f);
    assert(fabsf(LCTakeLevel(&a, &hold, 1.03) - 0.5f) < 0.00002f);
    assert(LCTakeLevel(&a, &hold, 1.1) == 0);
    const float invalid[] = {NAN, INFINITY};
    assert(LCMeanPower(invalid, 2, 1, 4) == 0);
    assert(LCMeanPower(NULL, 0, 0, 0) == 0);
    LCPublishPower(&b, 9);
    assert(LCTakeLevel(&b, &hold, 2) == 1);
    puts("Playback level tests OK");
}
