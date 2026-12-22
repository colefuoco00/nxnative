// kid-with-sword-remake L9.7: a new render target is zeroed by the clear of the pass that first attaches it (tex_zero_fill_rt, zp_take, zp_close in nvn_mtl.m), not by a copy.
// Through the public NVN interface: a target drawn into only in part (a scissored clear, drawn in the pass) reads zero outside the scissor; a target the game clears whole takes
// the game's colour; a new depth target reads zero outside its scissored clear (HookLink's test of nxnative main's port since X6, which has no switch to turn it off)
#define nvn_game_fps nvn_game_fps_mtl_default
#include "../nvn/nvn_mtl.m"
#undef nvn_game_fps
#define g_ft g_ft_hle
#include "../nvn/hle_nvn.c"
#undef g_ft
#define P(name) ((NVNT_##name)nvn_lookup(#name))
void *front_metal_layer(void) { return NULL; }
module_t *module_of(const void *p) { (void)p; return NULL; }
module_t *g_mod; int g_nmod;
void svc_thread_dump(void) {}
uint64_t now_ns(void) { return bp_now(); }
static int checks, failures;
static NVNdevice device;
static NVNqueue queues[2];
static NVNcommandBuffer command;
static NVNmemoryPool command_pool, texture_pool;
static uint8_t command_bytes[8192] __attribute__((aligned(16384)));
static uint8_t texture_bytes[12 * 16384] __attribute__((aligned(16384)));
static const float red[4] = {1, 0, 0, 1}, green[4] = {0, 1, 0, 1}, blue[4] = {0, 0, 1, 1};
static const uint8_t red_pixel[4] = {255, 0, 0, 255}, green_pixel[4] = {0, 255, 0, 255}, blue_pixel[4] = {0, 0, 255, 255};

static void require(int ok, const char *what) {
    if (!ok) { fprintf(stderr, "setup failed: %s\n", what); exit(2); }
}
static void pool_init(NVNmemoryPool *pool, void *memory, size_t bytes) {
    NVNmemoryPoolBuilder builder;
    P(nvnMemoryPoolBuilderSetDefaults)(&builder);
    P(nvnMemoryPoolBuilderSetDevice)(&builder, &device);
    P(nvnMemoryPoolBuilderSetStorage)(&builder, memory, bytes);
    require(P(nvnMemoryPoolInitialize)(pool, &builder), "memory pool");
}
static void texture_init(NVNtexture *texture, int slot, NVNformat format, int layers, int levels) {
    NVNtextureBuilder builder;
    P(nvnTextureBuilderSetDefaults)(&builder); P(nvnTextureBuilderSetDevice)(&builder, &device);
    P(nvnTextureBuilderSetSize2D)(&builder, 8, 8); P(nvnTextureBuilderSetFormat)(&builder, format);
    if (layers > 1) { P(nvnTextureBuilderSetTarget)(&builder, NVN_TEXTURE_TARGET_2D_ARRAY); P(nvnTextureBuilderSetDepth)(&builder, layers); }
    P(nvnTextureBuilderSetLevels)(&builder, levels);
    require(P(nvnTextureBuilderGetStorageSize)(&builder) <= 16384, "texture fits its storage slot");
    P(nvnTextureBuilderSetStorage)(&builder, &texture_pool, slot * 16384);
    require(P(nvnTextureInitialize)(texture, &builder), "texture");
}
static void begin(void) {
    P(nvnCommandBufferAddCommandMemory)(&command, &command_pool, 0, sizeof command_bytes);
    P(nvnCommandBufferBeginRecording)(&command);
}
static void submit(NVNqueue *queue) {
    NVNcommandHandle handle = P(nvnCommandBufferEndRecording)(&command);
    P(nvnQueueSubmitCommands)(queue, 1, &handle);
    P(nvnQueueFinish)(queue);
}
static void expect_color(const char *name, const NVNtexture *texture, const NVNtextureView *view, int size, const uint8_t expected[4]) {
    NVNcopyRegion region = {0, 0, 0, size, size, 1};
    uint8_t pixels[8 * 8 * 4]; memset(pixels, 0xee, sizeof pixels);
    P(nvnTextureReadTexels)(texture, view, &region, pixels);
    int matches = 0, count = size * size;
    for (int i = 0; i < count; i++) matches += !memcmp(pixels + i * 4, expected, 4);
    checks++; failures += matches != count;
    printf("%s: %d/%d expected pixels %s\n", name, matches, count, matches == count ? "PASS" : "FAIL");
}
static void check(int ok, const char *name) { checks++; failures += !ok; printf("%s: %s\n", name, ok ? "PASS" : "FAIL"); }
int main(void) { @autoreleasepool {
    setvbuf(stdout, NULL, _IOLBF, 0);
    NVNdeviceBuilder db;
    P(nvnDeviceBuilderSetDefaults)(&db);
    require(P(nvnDeviceInitialize)(&device, &db), "device");
    NVNqueueBuilder qb;
    P(nvnQueueBuilderSetDefaults)(&qb); P(nvnQueueBuilderSetDevice)(&qb, &device);
    require(P(nvnQueueInitialize)(&queues[0], &qb), "queue");
    pool_init(&command_pool, command_bytes, sizeof command_bytes);
    memset(texture_bytes, 0, sizeof texture_bytes);
    pool_init(&texture_pool, texture_bytes, sizeof texture_bytes);
    require(P(nvnCommandBufferInitialize)(&command, &device), "command buffer");
    uint64_t c0 = g_zp_cleared, g0 = g_zp_game;   // X6: nxnative main's port, always on

    // 1. Drawn into in part: a scissored clear draws a triangle in the pass the new target opens; outside the scissor it reads zero
    NVNtexture part; texture_init(&part, 0, NVN_FORMAT_RGBA8, 1, 1);
    const NVNtexture *pt[] = {&part};
    begin();
    P(nvnCommandBufferSetRenderTargets)(&command, 1, pt, NULL, NULL, NULL);
    P(nvnCommandBufferSetScissor)(&command, 0, 0, 4, 4);
    P(nvnCommandBufferClearColor)(&command, 0, green, 15);
    P(nvnCommandBufferSetScissor)(&command, 0, 0, 8, 8);
    submit(&queues[0]);
    { NVNcopyRegion r = {0, 0, 0, 8, 8, 1}; uint8_t px[8 * 8 * 4]; memset(px, 0xee, sizeof px); P(nvnTextureReadTexels)(&part, NULL, &r, px);
      int in = 0, out = 0, nout = 0; static const uint8_t zero[4] = {0, 0, 0, 0};
      for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) { const uint8_t *p = px + (y * 8 + x) * 4; if (x < 4 && y < 4) in += !memcmp(p, green_pixel, 4); else { nout++; out += !memcmp(p, zero, 4); } }
      printf("  part: %d/16 green inside the scissor, %d/%d zero outside\n", in, out, nout);
      check(in == 16 && out == nout, "a new target drawn into in part reads zero outside what was drawn"); }
    check(g_zp_cleared > c0, "it was zeroed by its pass's clear, not by a copy");

    // 2. Cleared whole by the game: the game's colour, and no zeros were needed
    NVNtexture whole; texture_init(&whole, 1, NVN_FORMAT_RGBA8, 1, 1);
    const NVNtexture *wt[] = {&whole};
    begin();
    P(nvnCommandBufferSetRenderTargets)(&command, 1, wt, NULL, NULL, NULL);
    P(nvnCommandBufferClearColor)(&command, 0, blue, 15);
    submit(&queues[0]);
    expect_color("a new target the game clears whole takes the game's colour", &whole, NULL, 8, blue_pixel);
    (void)g0;

    // 3. A new depth target: a scissored depth clear, zero elsewhere
    NVNtexture depth; texture_init(&depth, 2, NVN_FORMAT_DEPTH32F, 1, 1);
    begin();
    P(nvnCommandBufferSetRenderTargets)(&command, 0, NULL, NULL, &depth, NULL);
    P(nvnCommandBufferSetScissor)(&command, 0, 0, 4, 8);
    P(nvnCommandBufferClearDepthStencil)(&command, 0.5f, 1, 0, 0);
    P(nvnCommandBufferSetScissor)(&command, 0, 0, 8, 8);
    submit(&queues[0]);
    { NVNcopyRegion r = {0, 0, 0, 8, 8, 1}; float d[64]; for (int i = 0; i < 64; i++) d[i] = -1; P(nvnTextureReadTexels)(&depth, NULL, &r, d);
      int in = 0, out = 0; for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) { if (x < 4) in += d[y * 8 + x] == 0.5f; else out += d[y * 8 + x] == 0.0f; }
      printf("  depth: %d/32 at 0.5 inside the scissor, %d/32 zero outside\n", in, out);
      check(in == 32 && out == 32, "a new depth target reads zero outside its scissored clear"); }

    // 4. (L10.1) A new target in GPU-only memory made outside a pass's opening (a copy into part of it): its zeros come from a clear pass in the frame's command buffer
    static uint8_t gpu_bytes[2 * 16384] __attribute__((aligned(16384)));
    NVNmemoryPool gpu_pool;
    { NVNmemoryPoolBuilder pb; P(nvnMemoryPoolBuilderSetDefaults)(&pb); P(nvnMemoryPoolBuilderSetDevice)(&pb, &device);
      P(nvnMemoryPoolBuilderSetFlags)(&pb, NVN_MEMORY_POOL_FLAGS_CPU_NO_ACCESS | NVN_MEMORY_POOL_FLAGS_GPU_CACHED);
      P(nvnMemoryPoolBuilderSetStorage)(&pb, gpu_bytes, sizeof gpu_bytes); require(P(nvnMemoryPoolInitialize)(&gpu_pool, &pb), "GPU-only pool"); }
    NVNtexture src, dst;
    { NVNtextureBuilder tb; P(nvnTextureBuilderSetDefaults)(&tb); P(nvnTextureBuilderSetDevice)(&tb, &device); P(nvnTextureBuilderSetSize2D)(&tb, 8, 8); P(nvnTextureBuilderSetFormat)(&tb, NVN_FORMAT_RGBA8);
      P(nvnTextureBuilderSetStorage)(&tb, &texture_pool, 3 * 16384); require(P(nvnTextureInitialize)(&src, &tb), "copy source");
      P(nvnTextureBuilderSetFlags)(&tb, NVN_TEXTURE_FLAGS_COMPRESSIBLE);
      P(nvnTextureBuilderSetStorage)(&tb, &gpu_pool, 0); require(P(nvnTextureInitialize)(&dst, &tb), "GPU-only target"); }
    const NVNtexture *st[] = {&src};
    begin();
    P(nvnCommandBufferSetRenderTargets)(&command, 1, st, NULL, NULL, NULL);
    P(nvnCommandBufferClearColor)(&command, 0, green, 15);
    NVNcopyRegion sr = {0, 0, 0, 4, 4, 1}, dr = {0, 0, 0, 4, 4, 1};
    P(nvnCommandBufferCopyTextureToTexture)(&command, &src, NULL, &sr, &dst, NULL, &dr, 0);
    submit(&queues[0]);
    { NVNcopyRegion r = {0, 0, 0, 8, 8, 1}; uint8_t px[8 * 8 * 4]; memset(px, 0xee, sizeof px); P(nvnTextureReadTexels)(&dst, NULL, &r, px);
      int in = 0, out = 0, nout = 0; static const uint8_t zero[4] = {0, 0, 0, 0};
      for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) { const uint8_t *q = px + (y * 8 + x) * 4; if (x < 4 && y < 4) in += !memcmp(q, green_pixel, 4); else { nout++; out += !memcmp(q, zero, 4); } }
      printf("  GPU-only: %d/16 copied, %d/%d zero outside\n", in, out, nout);
      check(in == 16 && out == nout, "a new GPU-only target written in part by a copy reads zero elsewhere"); }
    check(g_zm_main > 0, "its zeros were cleared in the frame's command buffer");
    P(nvnTextureFinalize)(&src); P(nvnTextureFinalize)(&dst);

    P(nvnQueueFinalize)(&queues[0]);
    P(nvnTextureFinalize)(&part); P(nvnTextureFinalize)(&whole); P(nvnTextureFinalize)(&depth);
    P(nvnCommandBufferFinalize)(&command);
    P(nvnMemoryPoolFinalize)(&gpu_pool); P(nvnMemoryPoolFinalize)(&texture_pool); P(nvnMemoryPoolFinalize)(&command_pool);
    printf("zero by clear: %d checks, %d failed\n", checks, failures);
    return failures != 0;
} }
