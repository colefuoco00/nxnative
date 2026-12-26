// hle_romfs_stream.c against the real computer side (dm/tools/tests/test_romfs_stream.py starts dm/ios/tools/stream_server.py on this machine).
// usage: t_romfs_stream <folder for the phone's copies> <port> <game image> <shader image> <seconds> : reads both images through the stream from many threads for that long and compares
// every byte with the originals. The switch DM_STREAM_MB the server sends makes blocks go and come back; STREAM_AGE makes that quick
#include "../romfs_image.h"
#include "../dm_input.h"
#include <pthread.h>
#include <sys/mman.h>
#include <time.h>

static _Atomic uint64_t g_btn, g_btn_seen; static _Atomic int g_ly, g_remote;   // the controller the server plays (test_romfs_stream.py)
void dm_pad_set_player(int p, uint64_t b, int32_t lx, int32_t ly, int32_t rx, int32_t ry) { (void)lx; (void)rx; (void)ry; if (!p) { g_btn = b; g_btn_seen |= b; if (b) g_ly = ly; } }
void dm_remote_pad(int on) { g_remote |= 1 << on; }
static romfs_img *g_img[2]; static int g_orig[2]; static uint64_t g_size[2]; static time_t g_start, g_end; static _Atomic int g_bad; static _Atomic uint64_t g_reads;
static uint32_t rnd(uint32_t *s) { *s ^= *s << 13; *s ^= *s >> 17; *s ^= *s << 5; return *s; }
enum { AREA = 12 << 20 };
static void *reader(void *p) {
    uint32_t s = 2463534242u + (uint32_t)(intptr_t)p * 7919; char *a = malloc(3 << 20), *b = malloc(3 << 20);
    while (time(NULL) < g_end && !g_bad) {
        int big = rnd(&s) % 8 == 0; size_t n = rnd(&s) % (big ? 3u << 20 : 70000) + 1; uint64_t off = ((uint64_t)(time(NULL) - g_start) * AREA + rnd(&s) % AREA) % g_size[0];   // an area a second, as a player walks on
        ssize_t x = romfs_fd_pread(g_img[0]->fd, a, n, (off_t)off), y = pread(g_orig[0], b, n, (off_t)off);
        if (x != y || memcmp(a, b, (size_t)(x > 0 ? x : 0))) { fprintf(stderr, "game image differs at %llu + %zu: read %zd of %zd\n", (unsigned long long)off, n, x, y); g_bad = 1; }
        g_reads++;
    }
    free(a); free(b); return NULL;
}
static void *mapper(void *p) {   // as Metal has the shader image: mapped whole, a range asked for before it is touched
    uint32_t s = 88675123u + (uint32_t)(intptr_t)p * 104729; char *b = malloc(1 << 20);
    const char *m = mmap(NULL, g_size[1], PROT_READ, MAP_SHARED, g_img[1]->fd, 0); if (m == MAP_FAILED) { perror("mmap"); g_bad = 1; free(b); return NULL; }
    volatile char early = m[g_size[1] / 2]; (void)early;   // a page seen empty before its block came has to show the block after
    while (time(NULL) < g_end && !g_bad) {
        size_t n = rnd(&s) % (1u << 20) + 1; uint64_t off = ((uint64_t)rnd(&s) << 16 ^ rnd(&s)) % (g_size[1] - n);
        if (!romfs_fd_need(g_img[1]->fd, off, n) || pread(g_orig[1], b, n, (off_t)off) != (ssize_t)n || memcmp(m + off, b, n)) { fprintf(stderr, "shader image differs at %llu + %zu\n", (unsigned long long)off, n); g_bad = 1; }
        g_reads++;
    }
    munmap((void *)m, g_size[1]); free(b); return NULL;
}
int main(int argc, char **argv) {
    if (argc != 6) return 2;
    char p0[1024], p1[1024], log[1024]; pthread_t t[8]; struct stat st;
    snprintf(p0, sizeof p0, "%s/romfs.img", argv[1]); snprintf(p1, sizeof p1, "%s/shaders.img", argv[1]); snprintf(log, sizeof log, "%s/log.txt", argv[1]);
    FILE *l = fopen(log, "w"); if (!l) return 2; fprintf(l, "first line\n"); fclose(l);
    if (!romfs_stream_start((const char *const[]){p0, p1}, log, atoi(argv[2]), 8000)) { fprintf(stderr, "no computer\n"); return 3; }
    if (!getenv("DM_STREAM_TEST") || strcmp(getenv("DM_STREAM_TEST"), "a=b") || getenv("PATH_FROM_SERVER")) { fprintf(stderr, "switches: DM_STREAM_TEST=%s\n", getenv("DM_STREAM_TEST")); return 1; }
    const char *const path[2] = {p0, p1};
    for (int i = 0; i < 2; i++) {
        g_img[i] = romfs_image_open(path[i]); g_orig[i] = open(argv[3 + i], O_RDONLY);
        if (!g_img[i] || g_orig[i] < 0 || fstat(g_orig[i], &st)) { fprintf(stderr, "image %d does not open (errno %d)\n", i, errno); return 1; }
        g_size[i] = (uint64_t)st.st_size;
    }
    char c; if (romfs_fd_pread(g_img[0]->fd, &c, 1, (off_t)g_size[0]) != 0 || romfs_fd_need(g_img[1]->fd, g_size[1], 1)) { fprintf(stderr, "a read past the end\n"); return 1; }
    int other = open(log, O_RDONLY); if (romfs_fd_pread(other, &c, 1, 0) != 1 || c != 'f' || !romfs_fd_need(other, 0, 1)) { fprintf(stderr, "another file\n"); return 1; } close(other);
    l = fopen(log, "a"); fprintf(l, "last line\n"); fclose(l);
    g_start = time(NULL); g_end = g_start + atoi(argv[5]);
    for (intptr_t i = 0; i < 8; i++) pthread_create(&t[i], NULL, i < 6 ? reader : mapper, (void *)i);
    for (int i = 0; i < 8; i++) pthread_join(t[i], NULL);
    if (g_btn_seen != (DM_BTN_B | DM_BTN_ZL) || g_ly < 32000 || g_btn || g_remote != 3) { fprintf(stderr, "controller: buttons %#llx, now %#llx, stick %d, on/off %d\n", (unsigned long long)g_btn_seen, (unsigned long long)g_btn, g_ly, g_remote); g_bad = 1; }
    stat(p0, &st);
    printf("%s reads=%llu kept_mb=%.1f\n", g_bad ? "BAD" : "OK", (unsigned long long)g_reads, st.st_blocks * 512 / 1e6);
    if (!strcmp(getenv("DM_STREAM_MB"), "1000")) sleep(6);   // the map is saved every 5 s: the next start finds it
    return g_bad;
}
