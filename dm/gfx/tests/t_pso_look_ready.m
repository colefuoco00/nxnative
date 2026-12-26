// A draw's archive lookups with DM_PSO_NOWAIT (nvn_mtl.m pso_look_ready): one that takes longer than what is left of the frame's wait no longer holds the submit thread; the draw is
// skipped, the next draws of that frame do not wait at all, and once the lookup has ended the draw goes on. Real Metal 4 descriptors, an archive that answers when the test lets it
#include "../nvn/nvn_mtl.m"
void *front_metal_layer(void) { return NULL; }
module_t *module_of(const void *p) { (void)p; return NULL; }
module_t *g_mod; int g_nmod;
void svc_thread_dump(void) {}
uint64_t now_ns(void) { return bp_now(); }
static int checks, failed;
#define CHECK(c, label) do { checks++; if (!(c)) { failed++; fprintf(stderr, "FAIL: %s\n", label); } else printf("ok: %s\n", label); } while (0)
@interface SlowArchive : NSObject { @public dispatch_semaphore_t release; _Atomic int calls; } @end
@implementation SlowArchive
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTL4PipelineDescriptor *)descriptor error:(NSError **)error {
    (void)descriptor; (void)error; atomic_fetch_add(&calls, 1);
    dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER); dispatch_semaphore_signal(release);   // open for every caller once open
    return nil;
}
@end
int main(void) { @autoreleasepool {
    setenv("DM_PSO_ARCHIVE", "off", 1); setenv("DM_PSO_MANIFEST", "off", 1); setenv("DM_PSO_USER", "/dev/null", 1); setenv("DM_PSO_PREBUILD", "0", 1);
    setenv("DM_NVN_PREDICT", "0", 1); setenv("DM_PSO_MTL4", "1", 1); setenv("DM_PSO_NOWAIT", "1", 1); setenv("DM_PSO_NOWAIT_MS", "40", 1);
    mtl_init();
    if (!hybrid_on()) { printf("no Metal 4 bases on this system: nothing to check\n"); return 0; }
    NSError *error = nil;
    id<MTLLibrary> lib = [g_dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "vertex float4 v(uint n[[vertex_id]]) { float2 p[3]={float2(-1,-1),float2(3,-1),float2(-1,3)}; return float4(p[n],0,1); }\n"
        "fragment float4 f() { return float4(1,0,0,1); }\n" options:nil error:&error];
    if (!lib) { fprintf(stderr, "%s\n", error.localizedDescription.UTF8String); return 1; }
    NvProg *p = [NvProg new]; p->sh[0] = [NvShader new]; p->sh[1] = [NvShader new]; p->sh[1]->stage = 1;
    strcpy(p->sh[0]->key, "slow-vs"); strcpy(p->sh[1]->key, "slow-fs");
    p->sh[0]->fn = fn4_note([lib newFunctionWithName:@"v"], lib, @"v", nil); p->sh[1]->fn = fn4_note([lib newFunctionWithName:@"f"], lib, @"f", nil);
    p->sh[1]->rf.color_known = 1; p->sh[1]->rf.color_mask = 1;
    SlowArchive *slow = [SlowArchive new]; slow->release = dispatch_semaphore_create(0);
    NSArray *s4 = g_arch4, *s4p = g_arch4p; g_arch4 = g_arch4p = @[(id<MTL4Archive>)slow];
    state_reset(); memset(&g_pass, 0, sizeof g_pass); g_pass.cfmt[0] = 70; g_pass.samples = 1;
    pso_key k; pso_key_fill(&k, p->sh[0], p->sh[1], (uint32_t[8]){70}, 0, 0, 1, 0);
    MTLRenderPipelineDescriptor *d = pso_desc(&k, p->sh[0], p->sh[1], nil, 0); uint64_t off = pso_off(&k, p->sh[1], 0); sb_pair sb = sb_pair_of(&k, p->sh[0], p->sh[1]);

    atomic_store(&g_cur_frame, 10); uint64_t t0 = bp_now();
    CHECK(!pso_look_ready(d, off, sb), "a lookup that does not end is not waited for");
    double ms = (bp_now() - t0) / 1e6; CHECK(ms >= 30 && ms < 1000, "the draw waited for about the frame's 40 ms");
    t0 = bp_now(); CHECK(!pso_look_ready(d, off, sb) && pso_get(p, nil) == nil, "the frame's next draws are skipped");
    CHECK((bp_now() - t0) / 1e6 < 30, "they do not wait: the frame's wait is spent");
    CHECK(g_look_late == 3, "each is counted");
    atomic_store(&g_cur_frame, 11); t0 = bp_now(); CHECK(!pso_look_ready(d, off, sb), "the next frame waits again, within its own limit");
    ms = (bp_now() - t0) / 1e6; CHECK(ms >= 30 && ms < 1000, "for about 40 ms");
    CHECK(atomic_load(&slow->calls) == 1, "one lookup was handed over for all of them");
    dispatch_semaphore_signal(slow->release);
    int ready = 0; for (int i = 0; i < 100 && !ready; i++) { atomic_store(&g_cur_frame, 12 + i); ready = pso_look_ready(d, off, sb); }
    CHECK(ready && !g_look_run.count, "once the lookup has ended the draw goes on");
    id<MTLRenderPipelineState> ps = nil; for (int i = 0; i < 200 && !ps; i++) { atomic_store(&g_cur_frame, 200 + i); ps = pso_get(p, nil); }
    CHECK(ps != nil, "and gets its pipeline, built in the background as the archive lacks it");
    g_arch4 = s4; g_arch4p = s4p;
    printf("draw lookups: %d checks, %d failed\n", checks, failed);
    return failed != 0;
} }
