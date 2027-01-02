#import "PodAudio.h"
#import <MediaToolbox/MediaToolbox.h>
#include <math.h>
#import <os/lock.h>
#include <stdatomic.h>
#import <objc/runtime.h>

// Per-item storage prevents a queued or fading track from driving the foreground meter.
@interface PodLevels : NSObject {
@public
    os_unfair_lock gate;
    float *sample;
    unsigned used, rate;
    _Atomic(float) bars[10];
    _Atomic(float) center, boost;
    _Atomic(bool) stereo;
    _Atomic(uint64_t) stamp;
}
@end
@implementation PodLevels
- (void)dealloc { free(sample); }
@end
static char meterKey;
void PodSetSpeakerBoost(AVPlayerItem *item, float amount) {
    PodLevels *m = objc_getAssociatedObject(item, &meterKey);
    if (m) atomic_store(&m->boost, fmaxf(0, fminf(1, amount)));
}
BOOL PodReduceCenter(AVPlayerItem *item, float amount) {
    PodLevels *m = objc_getAssociatedObject(item, &meterKey);
    if (!m) return NO;
    atomic_store(&m->center, fmaxf(0, fminf(1, amount)));
    return atomic_load(&m->stereo);
}
NSArray<NSNumber *> *PodReadLevels(AVPlayerItem *item) {
    PodLevels *meter = objc_getAssociatedObject(item, &meterKey);
    if (!meter) return @[];
    uint64_t stamp = atomic_load(&meter->stamp);
    if (!stamp || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - stamp > 650000000) return @[];
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:10];
    for(int i=0;i<10;i++) [values addObject:@(atomic_load_explicit(&meter->bars[i],memory_order_relaxed))];
    return values;
}

// Only allocate while identifying. The render thread never waits for the UI.
void PodListen(AVPlayerItem *item, BOOL enabled) {
    PodLevels *m=objc_getAssociatedObject(item,&meterKey);
    if(!m) return;
    float *next=enabled ? calloc(192000*8,sizeof(float)) : NULL;
    os_unfair_lock_lock(&m->gate);
    float *old=m->sample;
    m->sample=next; m->used=0; m->rate=0;
    os_unfair_lock_unlock(&m->gate);
    free(old);
}
AVAudioPCMBuffer *PodSample(AVPlayerItem *item) {
    PodLevels *m=objc_getAssociatedObject(item,&meterKey);
    if(!m) return nil;
    os_unfair_lock_lock(&m->gate);
    unsigned rate=m->rate, count=m->used;
    float *data=NULL;
    if(rate && count==rate*8){ data=m->sample; m->sample=NULL; }
    os_unfair_lock_unlock(&m->gate);
    if(!data) return nil;
    AVAudioFormat *format=[[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate channels:1];
    AVAudioPCMBuffer *pcm=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:count];
    if(pcm){ pcm.frameLength=count; memcpy(pcm.floatChannelData[0],data,count*sizeof(float)); }
    free(data);
    // Convert high-resolution sources off the render thread for ShazamKit.
    if (!pcm || rate <= 48000) return pcm;
    AVAudioFormat *target = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:1];
    AVAudioConverter *converter = [[AVAudioConverter alloc] initFromFormat:format toFormat:target];
    AVAudioPCMBuffer *output = [[AVAudioPCMBuffer alloc] initWithPCMFormat:target frameCapacity:48000*8];
    if (!converter || !output) return nil;
    __block BOOL sent = NO;
    AVAudioConverterOutputStatus status = [converter convertToBuffer:output error:NULL withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount requested, AVAudioConverterInputStatus *state) {
        if (sent) { *state = AVAudioConverterInputStatus_EndOfStream; return nil; }
        sent = YES;
        *state = AVAudioConverterInputStatus_HaveData;
        return pcm;
    }];
    return status != AVAudioConverterOutputStatus_Error && output.frameLength ? output : nil;
}

typedef struct { double b0,b1,b2,a1,a2,z1[2],z2[2]; } Band;
typedef struct { Band filters[10]; double gains[10],headroom,sampleRate,boostGain; BOOL valid,hasEQ; void *meter; double coeff[10],low[2][10],decay; } PodDSP;
static void setup(MTAudioProcessingTapRef tap,void *info,void **state) { *state=info; }
static void finish(MTAudioProcessingTapRef tap) { PodDSP *d=MTAudioProcessingTapGetStorage(tap); CFRelease(d->meter); free(d); }
static void prepare(MTAudioProcessingTapRef tap,CMItemCount count,const AudioStreamBasicDescription *format) {
    PodDSP *d=MTAudioProcessingTapGetStorage(tap);
    d->valid = format->mFormatID==kAudioFormatLinearPCM && (format->mFormatFlags & kAudioFormatFlagIsFloat) && format->mBitsPerChannel==32 && format->mChannelsPerFrame<=2 && format->mSampleRate>0;
    if (!d->valid) return;
    d->sampleRate=format->mSampleRate;
    d->boostGain=1;
    d->decay=exp(-1.0/(0.14*format->mSampleRate));
    memset(d->low,0,sizeof(d->low));
    double freq[]={32,64,125,250,500,1000,2000,4000,8000,16000};
    for(int i=0;i<10;i++){
        d->coeff[i]=1-exp(-2*M_PI*fmin(freq[i]*1.414,format->mSampleRate*0.49)/format->mSampleRate);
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
    if (*actual<=0 || !buffers->mNumberBuffers) return;
    PodLevels * __unsafe_unretained meter = (__bridge PodLevels *)d->meter;
    if(buffers->mNumberBuffers && os_unfair_lock_trylock(&meter->gate)){
        AudioBuffer first=buffers->mBuffers[0];
        unsigned rate=(unsigned)d->sampleRate, stride=first.mNumberChannels;
        if(meter->sample && first.mData && stride && rate>=8000 && rate<=192000){
            if(meter->rate!=rate){meter->rate=rate;meter->used=0;}
            size_t available=MIN(*actual,first.mDataByteSize/(stride*sizeof(float)));
            for(unsigned k=0;k<available && meter->used<rate*8;k++)
                meter->sample[meter->used++]=((float*)first.mData)[k*stride];
        }
        os_unfair_lock_unlock(&meter->gate);
    }
    // Remove only the shared stereo component, retaining some center to avoid
    // silencing dual-mono recordings. Handles planar and interleaved Float32.
    AudioBuffer *left = &buffers->mBuffers[0];
    AudioBuffer *right = buffers->mNumberBuffers == 2 ? &buffers->mBuffers[1] : left;
    unsigned stride = left->mNumberChannels;
    BOOL stereo = left->mData && right->mData &&
        ((buffers->mNumberBuffers == 1 && stride == 2) ||
         (buffers->mNumberBuffers == 2 && stride == 1 && right->mNumberChannels == 1));
    atomic_store(&meter->stereo,stereo);
    float reduction = atomic_load(&meter->center);
    if (stereo && reduction > 0) {
        float *l = left->mData;
        float *r = (float *)right->mData + (stride == 2 ? 1 : 0);
        size_t count = MIN(*actual,MIN(left->mDataByteSize,right->mDataByteSize)/(stride*sizeof(float)));
        for (size_t n=0; n<count; n++) {
            size_t i = n*stride;
            float mid = (l[i]+r[i])*0.425f*reduction;
            l[i] -= mid; r[i] -= mid;
        }
    }
    // Apply the same gain to both channels. Limit against the whole buffer's
    // peak and recover gradually, so quieter music can use available headroom.
    float boost = atomic_load(&meter->boost);
    double gainStep = 0, startGain = 1;
    if (boost>0 && !d->hasEQ) {
        float peak=0;
        for (unsigned j=0;j<buffers->mNumberBuffers;j++) {
            AudioBuffer b=buffers->mBuffers[j];
            const float *p=b.mData;
            if (!p || b.mNumberChannels==0 || b.mNumberChannels>2) return;
            size_t count=MIN((size_t)*actual*b.mNumberChannels,b.mDataByteSize/sizeof(float));
            for (size_t i=0;i<count;i++) peak=fmaxf(peak,fabsf(p[i]));
        }
        double target=fmin(1+boost,1.0/fmax(peak,0.01));
        startGain=fmin(target,d->boostGain);
        d->boostGain=target-(target-startGain)*exp(-*actual/(0.12*d->sampleRate));
        gainStep=(d->boostGain-startGain)/(*actual);
    } else { d->boostGain=1; }
    double peaks[10]={0};
    unsigned base=0;
    for(unsigned j=0;j<buffers->mNumberBuffers;j++){
        AudioBuffer b=buffers->mBuffers[j]; float *p=b.mData;
        if(!p || b.mNumberChannels==0 || base+b.mNumberChannels>2) return;
        for(CMItemCount n=0;n<*actual*b.mNumberChannels && n<b.mDataByteSize/sizeof(float);n++){
            unsigned c=base+(unsigned)(n%b.mNumberChannels);
            double x=p[n]*d->headroom;
            if(d->hasEQ) for(int i=0;i<10;i++){
                Band *f=&d->filters[i];
                double y=x*f->b0+f->z1[c];
                f->z1[c]=f->b1*x-f->a1*y+f->z2[c]; f->z2[c]=f->b2*x-f->a2*y; x=y;
            }
            if(boost>0) x*=startGain+gainStep*(n/b.mNumberChannels);
            if(d->hasEQ || boost>0) p[n]=fmax(-1,fmin(1,x));
            // Adjacent low-pass differences approximate octave bands without altering playback.
            double previous=0;
            for(int i=0;i<10;i++){
                double *low=&d->low[c][i];
                *low+=d->coeff[i]*(x-*low);
                peaks[i]=fmax(peaks[i],fabs(*low-previous));
                previous=*low;
            }
        }
        base+=b.mNumberChannels;
    }
    double release=pow(d->decay,*actual);
    for(int i=0;i<10;i++){
        float old=atomic_load_explicit(&meter->bars[i],memory_order_relaxed);
        atomic_store_explicit(&meter->bars[i],fmax(old*release,peaks[i]),memory_order_relaxed);
    }
    atomic_store(&meter->stamp,clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
}
void PodApplyEQ(AVPlayerItem *item,AVAssetTrack *track,NSArray<NSNumber *> *gains) {
    if(gains.count!=10) return;
    PodDSP *d=calloc(1,sizeof(PodDSP)); if(!d) return;
    double peak=0;
    for(int i=0;i<10;i++){ d->gains[i]=fmax(-12,fmin(12,gains[i].doubleValue)); peak=fmax(peak,d->gains[i]); }
    PodLevels *levels=[PodLevels new];
    d->meter=(void *)CFBridgingRetain(levels);
    d->hasEQ=peak>0;
    for(int i=0;i<10;i++) if(d->gains[i]!=0) d->hasEQ=YES;
    d->headroom=pow(10,-peak/20);
    MTAudioProcessingTapCallbacks callbacks={kMTAudioProcessingTapCallbacksVersion_0,d,setup,finish,prepare,unprepare,process};
    MTAudioProcessingTapRef tap=NULL;
    if(MTAudioProcessingTapCreate(kCFAllocatorDefault,&callbacks,kMTAudioProcessingTapCreationFlag_PostEffects,&tap)!=noErr){ CFRelease(d->meter);free(d);return; }
    AVMutableAudioMixInputParameters *params=[AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    params.audioTapProcessor=tap;
    AVMutableAudioMix *mix=[AVMutableAudioMix audioMix]; mix.inputParameters=@[params];
    objc_setAssociatedObject(item,&meterKey,levels,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    item.audioMix=mix; CFRelease(tap);
}

// Read a bounded excerpt from the active ICY connection entirely in memory.
#import <AudioToolbox/AudioToolbox.h>
static OSStatus radioRead(void *context,SInt64 position,UInt32 requested,void *output,UInt32 *count) {
    NSData *data = (__bridge NSData *)context;
    *count = 0;
    if(position < 0 || (UInt64)position >= data.length) return noErr;
    *count = (UInt32)MIN(data.length-(NSUInteger)position,requested);
    [data getBytes:output range:NSMakeRange((NSUInteger)position,*count)];
    return noErr;
}
static SInt64 radioSize(void *context) { return ((__bridge NSData *)context).length; }
AVAudioPCMBuffer *PodDecodeRadio(NSData *bytes) {
    if(bytes.length < 4096 || bytes.length > 1024*1024) return nil;
    // A live MP3 excerpt can begin mid-packet. Verify the following frame
    // before stripping the partial packet. Keep other formats untouched.
    const UInt8 *p = bytes.bytes;
    static const int rates[] = {44100,48000,32000};
    static const int kbps[] = {0,32,40,48,56,64,80,96,112,128,160,192,224,256,320,0};
    for (NSUInteger i=0; i<2048; ++i) {
        if(p[i]!=255 || (p[i+1]&254)!=250) continue;
        int rate=(p[i+2]>>2)&3, bitrate=kbps[p[i+2]>>4];
        if(rate==3 || !bitrate) continue;
        NSUInteger j=i+144000*bitrate/rates[rate]+((p[i+2]>>1)&1);
        if(p[j]==255 && (p[j+1]&254)==250 && (p[j+2]&12)==(p[i+2]&12)) {
            if(i) bytes=[bytes subdataWithRange:NSMakeRange(i,bytes.length-i)];
            break;
        }
    }
    AudioFileID file = NULL;
    if(AudioFileOpenWithCallbacks((__bridge void *)bytes,radioRead,NULL,radioSize,NULL,0,&file)!=noErr) return nil;
    ExtAudioFileRef decoder = NULL;
    AVAudioPCMBuffer *pcm = nil;
    if(ExtAudioFileWrapAudioFileID(file,false,&decoder)==noErr) {
        AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:16000 channels:1];
        if(ExtAudioFileSetProperty(decoder,kExtAudioFileProperty_ClientDataFormat,sizeof(AudioStreamBasicDescription),format.streamDescription)==noErr) {
            UInt32 frames=16000*8;
            pcm=[[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:frames];
            pcm.frameLength=frames;
            if(!pcm || ExtAudioFileRead(decoder,&frames,pcm.mutableAudioBufferList)!=noErr || frames<16000*6) pcm=nil;
            else pcm.frameLength=frames;
        }
        ExtAudioFileDispose(decoder);
    }
    AudioFileClose(file);
    return pcm;
}
