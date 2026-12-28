#import <AVFoundation/AVFoundation.h>
void PodApplyEQ(AVPlayerItem *item, AVAssetTrack *track, NSArray<NSNumber *> *gains);
NSArray<NSNumber *> *PodReadLevels(AVPlayerItem *item);
