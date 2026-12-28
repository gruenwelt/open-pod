#import "PodAudio.h"
#import <MediaToolbox/MediaToolbox.h>
#include <math.h>

typedef struct { double b0,b1,b2,a1,a2,z1[2],z2[2]; } Band;
typedef struct { Band filters[10]; double gains[10],headroom; BOOL valid; } PodDSP;
static void setup(MTAudioProcessingTapRef tap,void *info,void **state) { *state=info; }
static void finish(MTAudioProcessingTapRef tap) { free(MTAudioProcessingTapGetStorage(tap)); }
static void prepare(MTAudioProcessingTapRef tap,CMItemCount count,const AudioStreamBasicDescription *format) {
    PodDSP *d=MTAudioProcessingTapGetStorage(tap);
    d->valid = format->mFormatID==kAudioFormatLinearPCM && (format->mFormatFlags & kAudioFormatFlagIsFloat) && format->mBitsPerChannel==32 && format->mChannelsPerFrame<=2 && format->mSampleRate>0;
    if (!d->valid) return;
    double freq[]={32,64,125,250,500,1000,2000,4000,8000,16000};
    for(int i=0;i<10;i++){
        if(freq[i]>=format->mSampleRate*0.49 || d->gains[i]==0){ d->filters[i]=(Band){.b0=1}; continue; }
        double w=2*M_PI*freq[i]/format->mSampleRate,A=pow(10,d->gains[i]/40),alpha=sin(w)/2.8,a0=1+alpha/A;
        d->filters[i]=(Band){.b0=(1+alpha*A)/a0,.b1=-2*cos(w)/a0,.b2=(1-alpha*A)/a0,.a1=-2*cos(w)/a0,.a2=(1-alpha/A)/a0};
    }
}
static void unprepare(MTAudioProcessingTapRef tap) {}
static void process(MTAudioProcessingTapRef tap,CMItemCount frames,MTAudioProcessingTapFlags flags,AudioBufferList *buffers,CMItemCount *actual,MTAudioProcessingTapFlags *outFlags) {
    *actual=0;
    if(MTAudioProcessingTapGetSourceAudio(tap,frames,buffers,outFlags,NULL,actual)!=noErr) return;
    PodDSP *d=MTAudioProcessingTapGetStorage(tap);
    if(!d->valid) return;
    unsigned base=0;
    for(unsigned j=0;j<buffers->mNumberBuffers;j++){
        AudioBuffer b=buffers->mBuffers[j]; float *p=b.mData;
        if(!p || b.mNumberChannels==0 || base+b.mNumberChannels>2) return;
        for(CMItemCount n=0;n<*actual*b.mNumberChannels && n<b.mDataByteSize/sizeof(float);n++){
            unsigned c=base+(unsigned)(n%b.mNumberChannels);
            double x=p[n]*d->headroom;
            for(int i=0;i<10;i++){
                Band *f=&d->filters[i];
                double y=x*f->b0+f->z1[c];
                f->z1[c]=f->b1*x-f->a1*y+f->z2[c]; f->z2[c]=f->b2*x-f->a2*y; x=y;
            }
            p[n]=fmax(-1,fmin(1,x));
        }
        base+=b.mNumberChannels;
    }
}
void PodApplyEQ(AVPlayerItem *item,AVAssetTrack *track,NSArray<NSNumber *> *gains) {
    if(gains.count!=10) return;
    PodDSP *d=calloc(1,sizeof(PodDSP)); if(!d) return;
    double peak=0;
    for(int i=0;i<10;i++){ d->gains[i]=fmax(-12,fmin(12,gains[i].doubleValue)); peak=fmax(peak,d->gains[i]); }
    d->headroom=pow(10,-peak/20);
    MTAudioProcessingTapCallbacks callbacks={kMTAudioProcessingTapCallbacksVersion_0,d,setup,finish,prepare,unprepare,process};
    MTAudioProcessingTapRef tap=NULL;
    if(MTAudioProcessingTapCreate(kCFAllocatorDefault,&callbacks,kMTAudioProcessingTapCreationFlag_PostEffects,&tap)!=noErr){ free(d);return; }
    AVMutableAudioMixInputParameters *params=[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    params.audioTapProcessor=tap;
    AVMutableAudioMix *mix=[AVMutableAudioMix audioMix]; mix.inputParameters=@[params];
    item.audioMix=mix; CFRelease(tap);
}
