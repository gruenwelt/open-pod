#import <AVFoundation/AVFoundation.h>
void PodApplyEQ(AVPlayerItem * _Nonnull item, AVAssetTrack * _Nonnull track, NSArray<NSNumber *> * _Nonnull gains);
NSArray<NSNumber *> * _Nonnull PodReadLevels(AVPlayerItem * _Nonnull item);
void PodListen(AVPlayerItem * _Nonnull item, BOOL enabled);
AVAudioPCMBuffer * _Nullable PodSample(AVPlayerItem * _Nonnull item);
AVAudioPCMBuffer * _Nullable PodDecodeRadio(NSData * _Nonnull bytes);
void PodSetSpeakerBoost(AVPlayerItem * _Nonnull item, float amount);
// Returns NO until a stereo processing tap is available.
BOOL PodReduceCenter(AVPlayerItem * _Nonnull item, float amount);
