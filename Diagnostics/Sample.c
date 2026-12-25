// SPDX-License-Identifier: GPL-2.0-or-later
// A single short PAL sample. No disk IO or encoding in the USB callbacks.
#include "evc.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <time.h>

#ifdef LIVE_SAMPLE
#include <stdatomic.h>
extern void live_video(const uint8_t *);
extern void live_audio(const int16_t *, int);
extern void live_progress(int);
static atomic_int cancelled;
void sample_cancel(void) { atomic_store(&cancelled,1); }
#endif

enum { SIZE = 720 * 576 * 2, MAX_V = 350, MAX_A = 48000 * 14, MAX_BLOCKS = 16000 };
static struct {
    uint8_t video[MAX_V][SIZE];
    int16_t pcm[MAX_A][2];
    uint64_t vt[MAX_V], at[MAX_BLOCKS];
    int complete[MAX_V], offsets[MAX_BLOCKS], lengths[MAX_BLOCKS];
    int active, nv, na, nb, bad, overflow;
} s;

static void video(void *ctx, const uint8_t *p, size_t n, int w, int h, uint64_t t, int ok) {
    (void)ctx;
#ifdef LIVE_SAMPLE
    if (ok && w==720 && h==576 && n==SIZE) live_video(p);
#endif
    if (!s.active) return;
    if (s.nv >= MAX_V || w != 720 || h != 576 || n != SIZE) { s.overflow = 1; return; }
    memcpy(s.video[s.nv], p, n);
    s.complete[s.nv] = ok;
    s.bad += !ok;
    s.vt[s.nv++] = t;
}

static void audio(void *ctx, const int16_t *p, size_t n, uint64_t t) {
    (void)ctx;
    if (!s.active) return;
    if (s.nb >= MAX_BLOCKS || n > (size_t)(MAX_A - s.na)) { s.overflow = 1; return; }
    memcpy(s.pcm[s.na], p, n * 4);
    s.offsets[s.nb] = s.na;
    s.lengths[s.nb] = (int)n;
    s.at[s.nb++] = t;
    s.na += (int)n;
#ifdef LIVE_SAMPLE
    live_audio(p,(int)n);
#endif
}

static int save(const char *file, const void *p, size_t n) {
    FILE *f = fopen(file, "wbx");
    if (!f) { perror(file); return 1; }
    int err = fwrite(p, 1, n, f) != n || fflush(f) || fsync(fileno(f));
    return fclose(f) != 0 || err;
}

static int flush_sample(void) {
    if (!s.nv && !s.na) return 1;
    int err = save("frames.uyvy", s.video, (size_t)s.nv * SIZE);
    err |= save("sound.s16le", s.pcm, (size_t)s.na * 4);
    FILE *log = fopen("arrivals.csv","wx");
    if (!log) return 1;
    fprintf(log,"track,offset,count,host_ns,complete\n");
    for (int i=0;i<s.nv;i++)
        fprintf(log,"video,%d,1,%llu,%d\n",i,(unsigned long long)s.vt[i],s.complete[i]);
    for (int i=0;i<s.nb;i++)
        fprintf(log,"audio,%d,%d,%llu,\n",s.offsets[i],s.lengths[i],(unsigned long long)s.at[i]);
    err |= ferror(log) || fflush(log) || fsync(fileno(log));
    err |= fclose(log) != 0;
    printf("Saved %d video frames (%d flagged incomplete), %d PCM frames, %d audio blocks. Write errors=%d\n",
           s.nv, s.bad, s.na, s.nb, err);
    return err || s.overflow || !s.nv || !s.na;
}

// For an offline mux and decode check: neutral test frames and empty levels.
static int fixture(void) {
    uint8_t data[SIZE];
    int16_t zeros[1920*2] = {0};
    s.active=1;
    for (int i=0; i<25; i++) {
        for (int j=0; j<SIZE; j+=2) { data[j]=128; data[j+1]=16+i*8; }
        video(NULL, data, SIZE, 720, 576, (i+1)*40000000ULL, 1);
        audio(NULL, zeros, 1920, (i+1)*40000000ULL);
    }
    return flush_sample();
}

#ifdef LIVE_SAMPLE
int sample_live(const char *path) {
    int argc=3;
    const char *argv[]={"sample", "--fuji", path};
#else
int main(int argc, char **argv) {
#endif
    setbuf(stdout, NULL);
    umask(0077);
    if (argc != 3 || (strcmp(argv[1],"--fuji") && strcmp(argv[1],"--fixture"))) return 2;
    if (mkdir(argv[2],0700) || chdir(argv[2])) { perror("New sample directory"); return 2; }
    if (!strcmp(argv[1],"--fixture")) return fixture();
    unsetenv("EVC_DUMP_STREAM");
    evc *d=NULL;
    if (evc_open(&d,1) || !d) return 3;
    if (evc_init(d,EVC_STD_PAL,EVC_INPUT_COMPOSITE) || evc_start(d,video,audio,NULL)) {
        evc_close(d); return 4;
    }
    evc_stats stats={0}, before={0};
    evc_get_stats(d,&stats);
    if (!stats.audio_started) { evc_stop(d); evc_close(d); return 5; }
    uint64_t begin=clock_gettime_nsec_np(CLOCK_MONOTONIC), next=0, start=0, report=0;
    int ok=0, consecutive=0, polls=0, locked=0, colors=0, vcr=0, failed=0;
    puts("Armed for up to 120 seconds. Waiting for PAL with VCR detection. No media retained yet.");
#ifdef LIVE_SAMPLE
    live_progress(-1);
    int shown=13;
#endif
    for (;;) {
#ifdef LIVE_SAMPLE
        if (atomic_load(&cancelled)) break;
#endif
        if (evc_poll(d,15) || !evc_alive(d) || s.overflow) break;
        uint64_t now=clock_gettime_nsec_np(CLOCK_MONOTONIC);
        if (!s.active && now-begin >= 120000000000ULL) break;
        if (s.active && now-start >= 12000000000ULL) { ok=1; break; }
#ifdef LIVE_SAMPLE
        if (s.active) {
            int remain=12-(int)((now-start)/1000000000);
            if (remain != shown) { shown=remain; live_progress(shown); }
        }
#endif
        if (now<next) continue;
        next=now+100000000;
        evc_signal sig={0};
        int readOK=evc_get_signal(d,&sig)==0;
        int pal=readOK && sig.video_present && sig.hlock && sig.detected_fmt==4 && (sig.gen_stat & 0x40000);
        int tape=readOK && (sig.gen_stat & 0x800000);
        if (!s.active) {
            consecutive = pal && tape ? consecutive+1 : 0;
            if (consecutive<2) continue;
            evc_get_stats(d,&before);
            s.active=1;
            start=now; report=now+1000000000;
            puts("Playback detected. Saving a 12-second sample.");
        }
        polls++; locked+=pal; vcr+=tape; colors+=readOK && (sig.gen_stat & 0x80000); failed+=!readOK;
        if (now>=report) {
            printf("%.2fs frames=%d bad=%d PCM=%d PAL=%d/%d color=%d/%d VCR=%d/%d\n",
                   (now-start)/1e9,s.nv,s.bad,s.na,locked,polls,colors,polls,vcr,polls);
            report+=1000000000;
        }
    }
    s.active=0;
#ifdef LIVE_SAMPLE
    live_progress(s.nv ? 0 : -3);
#endif
    if (s.nv) puts("End of sample. STOP the Panasonic.");
    evc_get_stats(d,&stats);
    int stop=evc_stop(d);
    evc_close(d);
    printf("PAL=%d/%d color=%d/%d VCR=%d/%d read failures=%d stop=%d overflow=%d\n",
           locked,polls,colors,polls,vcr,polls,failed,stop,s.overflow);
    printf("USB errors V/A=%llu/%llu short/long=%llu/%llu\n",
        (unsigned long long)(stats.iso_errors-before.iso_errors+stats.video_transfer_errors-before.video_transfer_errors),
        (unsigned long long)(stats.audio_errors-before.audio_errors+stats.audio_transfer_errors-before.audio_transfer_errors),
        (unsigned long long)(stats.short_runs-before.short_runs),(unsigned long long)(stats.long_runs-before.long_runs));
    int err=flush_sample();
    return (!ok || err || stop) ? 6 : 0;
}
