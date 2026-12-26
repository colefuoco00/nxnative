// The phone's side of a test build that reads its game files from a computer over USB (romfs_stream.h). The computer (dm/ios/tools/stream_server.py) connects through usbmuxd and keeps
// NDATA connections open; a thread that needs blocks takes one, asks for a run of them and writes them into the image's sparse file. While the cable is out the game waits where it reads.
// The computer's controller comes the same way, as player 1's. <image>.map says which blocks the file holds, so the next start fetches only what is new.
#include "romfs_stream.h"
#include "dm_input.h"
#include "stick_deadzone.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <time.h>

enum { BLK = 128 << 10, RUN = 32, NDATA = 8, NONE = 0, HAVE = 1, BUSY = 2 };
#ifndef STREAM_AGE
#define STREAM_AGE 30   // seconds a block stays after a read, whatever the size (the test shortens it)
#endif
#ifndef MSG_NOSIGNAL   // Apple's systems: SO_NOSIGPIPE instead (greet)
#define MSG_NOSIGNAL 0
#endif
#define SLOG(...) do { fprintf(stderr, "[stream] " __VA_ARGS__); fputc('\n', stderr); } while (0)
typedef struct { char magic[8]; uint32_t kind, env_len; uint64_t size[ROMFS_STREAM_FILES], id[ROMFS_STREAM_FILES]; } hello_msg;   // kind 0: a data connection, 1: the log's, 2: the controller's
typedef struct { uint32_t ok, pad; uint64_t run; } hello_ack;
typedef struct { uint32_t file, len; uint64_t off; } block_req;
typedef struct { uint32_t on, buttons; int16_t axis[4]; } pad_msg;   // buttons: DM_BTN_* by position; axis: left x, y, right x, y; on: the computer has a controller
typedef struct { char magic[8]; uint64_t size, id; } map_head;
typedef struct { int fd; dev_t dev; ino_t ino; uint64_t size, id, have; uint32_t n; uint8_t *st; uint32_t *touch; char path[1024]; } image;

static image g_im[ROMFS_STREAM_FILES];
static pthread_mutex_t g_l = PTHREAD_MUTEX_INITIALIZER;   // every field below and the images' st, touch and have
static pthread_cond_t g_c = PTHREAD_COND_INITIALIZER;     // a block arrived, a connection came or went back, the images are open
static pthread_rwlock_t g_ev = PTHREAD_RWLOCK_INITIALIZER;   // read: a pread of blocks known to be there; write: taking blocks away
static int g_conn[NDATA], g_nconn, g_open, g_ready, g_dirty, g_waiting;   // g_open: data connections, free (g_conn) or in use
static hello_msg g_hello;
static char *g_env;
static char g_log[1024];
static uint64_t g_run, g_cap = 3000ull << 20, g_got_bytes, g_got_n, g_wait_us, g_wait_max;

static uint64_t now_us(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint64_t)t.tv_sec * 1000000 + (uint64_t)t.tv_nsec / 1000; }
static uint32_t now_s(void) { return (uint32_t)(now_us() / 1000000) + 1; }
static int send_all(int fd, const void *p, size_t n) {
    while (n) { ssize_t r = send(fd, p, n, MSG_NOSIGNAL); if (r < 0 && errno == EINTR) continue; if (r <= 0) return 0; p = (const char *)p + r; n -= (size_t)r; }
    return 1;
}
static int recv_all(int fd, void *p, size_t n) {
    while (n) { ssize_t r = recv(fd, p, n, 0); if (r < 0 && errno == EINTR) continue; if (r <= 0) return 0; p = (char *)p + r; n -= (size_t)r; }
    return 1;
}

// ---- which blocks a file holds ----
static void map_name(const image *m, char out[1100], const char *end) { snprintf(out, 1100, "%s.map%s", m->path, end); }
static void map_save(image *m) {   // one thread at a time (the housekeeper): the data first, so the map never names a block the disk lacks
    char tmp[1100], to[1100]; map_name(m, tmp, ".new"); map_name(m, to, "");
    uint8_t *st = malloc(m->n); if (!st) return;
    pthread_mutex_lock(&g_l); for (uint32_t i = 0; i < m->n; i++) st[i] = m->st[i] == HAVE; pthread_mutex_unlock(&g_l);
    map_head h = {.magic = "DMSMAP1", .size = m->size, .id = m->id};
    fsync(m->fd);
    FILE *f = fopen(tmp, "wb");
    if (f) { int ok = fwrite(&h, sizeof h, 1, f) == 1 && fwrite(st, 1, m->n, f) == m->n; if (fclose(f)) ok = 0; if (!ok || rename(tmp, to)) SLOG("cannot save %s (errno %d)", to, errno); }
    free(st);
}
static int image_open(image *m, uint64_t size, uint64_t id) {
    struct stat st; char name[1100]; map_head h; int kept = 0;
    m->size = size; m->id = id; m->n = (uint32_t)((size + BLK - 1) / BLK); m->have = 0;
    m->st = calloc(m->n, 1); m->touch = calloc(m->n, sizeof *m->touch);
    if (!m->st || !m->touch || (m->fd = open(m->path, O_RDWR | O_CREAT, 0644)) < 0 || fstat(m->fd, &st)) return 0;
    map_name(m, name, "");
    FILE *f = (uint64_t)st.st_size == size ? fopen(name, "rb") : NULL;
    if (f) { kept = fread(&h, sizeof h, 1, f) == 1 && !memcmp(h.magic, "DMSMAP1", 8) && h.size == size && h.id == id && fread(m->st, 1, m->n, f) == m->n; fclose(f); }
    if (!kept) {   // another version of the file, or none yet: start it empty
        memset(m->st, 0, m->n); unlink(name);
        if (ftruncate(m->fd, 0) || ftruncate(m->fd, (off_t)size)) return 0;
    }
    for (uint32_t i = 0; i < m->n; i++) if (m->st[i] == HAVE) { m->have += BLK; m->touch[i] = 1; } else m->st[i] = NONE;
    if (fstat(m->fd, &st)) return 0;
    m->dev = st.st_dev; m->ino = st.st_ino;
    SLOG("%s: %.2f GB, %.2f GB of it already here", m->path, size / 1e9, m->have / 1e9);
    return 1;
}
static image *image_of(int fd) {   // each reader opens the image itself: known by its file, not its descriptor
    struct stat st; if (fstat(fd, &st)) return NULL;
    for (int i = 0; i < ROMFS_STREAM_FILES; i++) if (g_im[i].ino == st.st_ino && g_im[i].dev == st.st_dev) return &g_im[i];
    return NULL;
}

// ---- fetching ----
static int conn_get(void) {
    pthread_mutex_lock(&g_l);
    while (!g_nconn) {
        if (!g_open && !g_waiting) { g_waiting = 1; SLOG("the computer is not connected: waiting for it"); }
        pthread_cond_wait(&g_c, &g_l);
    }
    if (g_waiting) { g_waiting = 0; SLOG("the computer is back"); }
    int c = g_conn[--g_nconn];
    pthread_mutex_unlock(&g_l); return c;
}
static void conn_put(int c, int fresh) {   // with no room the oldest goes: it is one the cable left behind
    int gone = -1;
    pthread_mutex_lock(&g_l);
    g_open += fresh;
    if (g_nconn == NDATA) { gone = g_conn[0]; memmove(g_conn, g_conn + 1, (NDATA - 1) * sizeof *g_conn); g_nconn--; g_open--; }
    g_conn[g_nconn++] = c;
    pthread_cond_broadcast(&g_c); pthread_mutex_unlock(&g_l);
    if (gone >= 0) close(gone);
}
static void conn_drop(int c) { close(c); pthread_mutex_lock(&g_l); g_open--; pthread_mutex_unlock(&g_l); }
static int fetch(image *m, uint32_t b, uint32_t n) {   // blocks the caller marked BUSY
    uint64_t off = (uint64_t)b * BLK, len = (uint64_t)n * BLK, t0 = now_us(); if (len > m->size - off) len = m->size - off;
    char *buf = malloc(len); if (!buf) return 0;
    block_req r = {.file = (uint32_t)(m - g_im), .len = (uint32_t)len, .off = off};
    for (;;) {
        int c = conn_get();
        if (send_all(c, &r, sizeof r) && recv_all(c, buf, len)) { conn_put(c, 0); break; }
        conn_drop(c);   // the cable, or the computer's side ended: ask again on the next connection
    }
    for (uint64_t at = 0; at < len;) {
        ssize_t w = pwrite(m->fd, buf + at, len - at, (off_t)(off + at));
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) { int e = errno ? errno : EIO; free(buf); SLOG("[RED] cannot keep %llu bytes of %s (errno %d%s)", (unsigned long long)len, m->path, e, e == ENOSPC ? ": the phone is full" : ""); errno = e; return 0; }
        at += (uint64_t)w;
    }
    free(buf);
    uint64_t us = now_us() - t0;
    pthread_mutex_lock(&g_l); g_got_bytes += len; g_got_n++; g_wait_us += us; if (us > g_wait_max) g_wait_max = us; pthread_mutex_unlock(&g_l);
    return 1;
}
static int need_blocks(image *m, uint64_t off, uint64_t size) {
    if (!size) return 1;
    if (off >= m->size || size > m->size - off) { errno = EINVAL; return 0; }
    uint32_t b = (uint32_t)(off / BLK), e = (uint32_t)((off + size - 1) / BLK) + 1, t = now_s();
    pthread_mutex_lock(&g_l);
    while (b < e) {
        if (m->st[b] == HAVE) { m->touch[b++] = t; continue; }
        if (m->st[b] == BUSY) { pthread_cond_wait(&g_c, &g_l); continue; }
        uint32_t n = 0; while (b + n < e && n < RUN && m->st[b + n] == NONE) { m->st[b + n] = BUSY; n++; }
        pthread_mutex_unlock(&g_l);
        int ok = fetch(m, b, n), err = errno;
        pthread_mutex_lock(&g_l);
        t = now_s();
        for (uint32_t i = 0; i < n; i++) { m->st[b + i] = ok ? HAVE : NONE; m->touch[b + i] = t; }
        if (ok) { m->have += (uint64_t)n * BLK; g_dirty = 1; }
        pthread_cond_broadcast(&g_c);
        if (!ok) { pthread_mutex_unlock(&g_l); errno = err; return 0; }
        b += n;
    }
    pthread_mutex_unlock(&g_l); return 1;
}
static ssize_t stream_read(int fd, void *buf, size_t size, off_t off) {
    image *m = image_of(fd);
    if (!m) return pread(fd, buf, size, off);
    if (off < 0) { errno = EINVAL; return -1; }
    if ((uint64_t)off >= m->size || !size) return 0;
    if (size > m->size - (uint64_t)off) size = (size_t)(m->size - (uint64_t)off);
    uint32_t a = (uint32_t)((uint64_t)off / BLK), e = (uint32_t)(((uint64_t)off + size - 1) / BLK) + 1;
    for (;;) {
        if (!need_blocks(m, (uint64_t)off, size)) return -1;
        pthread_rwlock_rdlock(&g_ev);   // held over the read: no block of it can go in between
        pthread_mutex_lock(&g_l); int all = 1; for (uint32_t i = a; i < e && all; i++) all = m->st[i] == HAVE; pthread_mutex_unlock(&g_l);
        if (all) { ssize_t r = pread(fd, buf, size, off); int err = errno; pthread_rwlock_unlock(&g_ev); errno = err; return r; }
        pthread_rwlock_unlock(&g_ev);
    }
}
static int stream_need(int fd, uint64_t off, uint64_t size) { image *m = image_of(fd); return !m || need_blocks(m, off, size); }
static const romfs_stream_ops g_ops = {stream_read, stream_need};

// ---- keeping the phone's copy small ----
typedef struct { uint32_t touch, b; } old_block;
static int by_age(const void *a, const void *b) { uint32_t x = ((const old_block *)a)->touch, y = ((const old_block *)b)->touch; return (x > y) - (x < y); }
static void evict(image *m, uint64_t bytes) {   // the blocks read longest ago, but none read within STREAM_AGE, nor the last, which is not a whole block
    old_block *v = malloc(m->n * sizeof *v); uint32_t n = 0, t = now_s(); if (!v) return;
    pthread_rwlock_wrlock(&g_ev); pthread_mutex_lock(&g_l);
    for (uint32_t i = 0; i + 1 < m->n; i++) if (m->st[i] == HAVE && m->touch[i] + STREAM_AGE < t) v[n++] = (old_block){m->touch[i], i};
    pthread_mutex_unlock(&g_l); pthread_rwlock_unlock(&g_ev);
    qsort(v, n, sizeof *v, by_age);
    if (n > bytes / BLK) n = (uint32_t)(bytes / BLK);
    pthread_rwlock_wrlock(&g_ev); pthread_mutex_lock(&g_l);
    uint32_t k = 0;
    for (uint32_t i = 0; i < n; i++) if (m->st[v[i].b] == HAVE && m->touch[v[i].b] == v[i].touch) { m->st[v[i].b] = BUSY; v[k++] = v[i]; }   // not one read since the list was made
    m->have -= (uint64_t)k * BLK;
    pthread_mutex_unlock(&g_l); pthread_rwlock_unlock(&g_ev);
    if (k) map_save(m);   // before the blocks go: the map never names one the file has lost
    for (uint32_t i = 0; i < k; i++) {
#ifdef F_PUNCHHOLE
        fpunchhole_t ph = {.fp_offset = (off_t)v[i].b * BLK, .fp_length = BLK};
        if (fcntl(m->fd, F_PUNCHHOLE, &ph)) { static int once; if (!once++) SLOG("F_PUNCHHOLE failed (errno %d): the phone's copy keeps growing", errno); }
#endif
    }
    pthread_mutex_lock(&g_l); for (uint32_t i = 0; i < k; i++) m->st[v[i].b] = NONE; pthread_cond_broadcast(&g_c); pthread_mutex_unlock(&g_l);
    if (k) SLOG("%.0f MB of the oldest game files dropped", k * (double)BLK / 1e6);
    free(v);
}
static void *housekeeper(void *p) {
    (void)p; unsigned tick = 0; uint64_t last_n = 0;
#ifdef __APPLE__
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
#endif
    for (;; tick++) {
        usleep(500000);
        pthread_mutex_lock(&g_l);
        int ready = g_ready, dirty = g_dirty && tick % 10 == 0; uint64_t have = g_im[0].have, all = have + g_im[1].have, n = g_got_n, bytes = g_got_bytes, us = g_wait_us, mx = g_wait_max;
        if (dirty) g_dirty = 0;
        if (tick % 60 == 0) g_wait_max = 0;
        pthread_mutex_unlock(&g_l);
        if (!ready) continue;
        struct statvfs fs; uint64_t room = statvfs(g_im[0].path, &fs) ? UINT64_MAX : (uint64_t)fs.f_bavail * fs.f_frsize;
        if (have > g_cap) evict(&g_im[0], have - g_cap + g_cap / 10);
        else if (tick % 4 == 0 && room < 3ull << 30 && have > 512ull << 20) evict(&g_im[0], 256ull << 20);   // the game's own files on the disk need the room more
        if (dirty) for (int i = 0; i < ROMFS_STREAM_FILES; i++) map_save(&g_im[i]);
        if (tick % 60 == 0 && n != last_n) {   // a stutter in the game's log beside a long wait here is the cable's, not the game's
            SLOG("%llu fetches, %.1f MB in all, %.1f ms each, longest in the last 30 s %.1f ms; %.2f GB kept on the phone", (unsigned long long)n, bytes / 1e6, us / 1e3 / (double)n, mx / 1e3, all / 1e9);
            last_n = n;
        }
    }
    return NULL;
}

// ---- the computer's connections ----
static void *log_sender(void *p) {   // the whole log from its start, then what is added; an empty piece each second finds a dead connection
    int c = (int)(intptr_t)p, f = open(g_log, O_RDONLY); char buf[32768]; unsigned idle = 0;
    while (f >= 0) {
        ssize_t r = read(f, buf, sizeof buf); uint32_t n = r > 0 ? (uint32_t)r : 0;
        if (!n && idle++ % 4) { usleep(250000); continue; }
        if (!send_all(c, &n, sizeof n) || !send_all(c, buf, n)) break;
        if (n) idle = 0; else usleep(250000);
    }
    if (f >= 0) close(f);
    close(c); return NULL;
}
__attribute__((weak)) void dm_remote_pad(int on) { (void)on; }   // DmGamepad.m: the touch controls hide while the computer's controller plays
static void *pad_receiver(void *p) {   // a message at each change and twice a second: without one for 5 s the cable is out, and nothing stays pressed
    int c = (int)(intptr_t)p, on = 0; pad_msg m;
#ifdef __APPLE__
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
    while (recv_all(c, &m, sizeof m)) {
        int32_t s[4]; uint64_t b = dm_pad_letters() ? dm_face_by_letter(m.buttons) : m.buttons;
        for (int i = 0; i < 4; i += 2) stick_deadzone_stick_f((float)m.axis[i] / 32767.0f, (float)m.axis[i + 1] / 32767.0f, stick_deadzone_for(i / 2, STICK_DEADZONE_GC_DEFAULT), &s[i], &s[i + 1]);
        if (!m.on != !on) { on = !!m.on; SLOG("the computer's controller: %s", on ? "player 1" : "gone"); dm_remote_pad(on); if (!on) dm_pad_set_player(0, 0, 0, 0, 0, 0); }
        if (on) dm_pad_set_player(0, b, s[0], s[1], s[2], s[3]);
    }
    if (on) { dm_pad_set_player(0, 0, 0, 0, 0, 0); dm_remote_pad(0); }
    close(c); return NULL;
}
static void timeouts(int c, int s) { struct timeval tv = {.tv_sec = s}; setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv); }
static void greet(int c) {
    hello_msg h; char *env = NULL; int one = 1;
    timeouts(c, 5); setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
#ifdef SO_NOSIGPIPE
    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
    if (!recv_all(c, &h, sizeof h) || memcmp(h.magic, "DMSTRM1", 8) || h.env_len > 1 << 16 || !(env = calloc(1, h.env_len + 1)) || !recv_all(c, env, h.env_len)) { free(env); close(c); return; }
    int ok = 1;
    if (!g_ready) {   // the first connection: this thread is the only one that opens the images
        for (int i = 0; i < ROMFS_STREAM_FILES && ok; i++) if (!h.size[i] || h.size[i] > 1ull << 40 || !image_open(&g_im[i], h.size[i], h.id[i])) ok = 0;
        if (ok) { pthread_mutex_lock(&g_l); g_hello = h; g_env = env; env = NULL; g_ready = 1; g_romfs_stream = &g_ops; pthread_cond_broadcast(&g_c); pthread_mutex_unlock(&g_l); }
        else SLOG("[RED] the images cannot be made on the phone (errno %d)", errno);
    } else if (memcmp(h.size, g_hello.size, sizeof h.size) || memcmp(h.id, g_hello.id, sizeof h.id)) { ok = 0; SLOG("[RED] the computer now offers other game files: start the app again"); }
    free(env);
    hello_ack a = {.ok = (uint32_t)ok, .run = g_run};
    if (!send_all(c, &a, sizeof a) || !ok) { close(c); return; }
    if (h.kind) { pthread_t t; if (pthread_create(&t, NULL, h.kind == 1 ? log_sender : pad_receiver, (void *)(intptr_t)c)) close(c); else pthread_detach(t); return; }
    timeouts(c, 20); conn_put(c, 1);
}
static int listen_on(int port) {
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons((uint16_t)port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)}; int one = 1, s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) return -1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 32)) { int e = errno; close(s); errno = e; return -1; }
    return s;
}
static void *listener(void *p) {   // iOS may take the socket away while the app is in the background: made again
    int port = (int)(intptr_t)p, s = -1, last = 0;
    for (;;) {
        if (s < 0 && (s = listen_on(port)) < 0) { if (errno != last) { last = errno; SLOG("cannot listen on port %d (errno %d), trying again", port, errno); } usleep(300000); continue; }
        last = 0;
        int c = accept(s, NULL, NULL);
        if (c >= 0) greet(c);
        else if (errno != EINTR && errno != ECONNABORTED) { close(s); s = -1; usleep(200000); }
    }
    return NULL;
}
static void switches(char *env) {   // one KEY=VALUE per line; they win over the app's own files, so a run can be set up on the computer
    for (char *s = NULL, *l = strtok_r(env, "\r\n", &s); l; l = strtok_r(NULL, "\r\n", &s)) {
        char *eq = strchr(l, '=');
        if (!eq || (strncmp(l, "DM_", 3) && strncmp(l, "MTL_", 4))) continue;
        *eq = 0; setenv(l, eq + 1, 1); SLOG("switch %s=%s", l, eq + 1);
    }
}
int romfs_stream_start(const char *const path[ROMFS_STREAM_FILES], const char *log, int port, int wait_ms) {
    pthread_t t; struct timespec until;
    for (int i = 0; i < ROMFS_STREAM_FILES; i++) snprintf(g_im[i].path, sizeof g_im[i].path, "%s", path[i]);
    snprintf(g_log, sizeof g_log, "%s", log); g_run = (uint64_t)time(NULL);
    if (pthread_create(&t, NULL, listener, (void *)(intptr_t)port)) return 0;
    pthread_detach(t);
    clock_gettime(CLOCK_REALTIME, &until); until.tv_sec += wait_ms / 1000; until.tv_nsec += wait_ms % 1000 * 1000000L; if (until.tv_nsec >= 1000000000L) { until.tv_sec++; until.tv_nsec -= 1000000000L; }
    pthread_mutex_lock(&g_l); while (!g_ready && pthread_cond_timedwait(&g_c, &g_l, &until) != ETIMEDOUT) {} int ok = g_ready; pthread_mutex_unlock(&g_l);
    if (!ok) return 0;
    switches(g_env);
    const char *cap = getenv("DM_STREAM_MB");
    if (cap && atoll(cap) > 0) g_cap = (uint64_t)atoll(cap) << 20;
    if (!pthread_create(&t, NULL, housekeeper, NULL)) pthread_detach(t);
    return 1;
}
