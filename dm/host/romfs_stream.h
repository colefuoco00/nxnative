// A test build's game files, read from a computer over USB as the game asks for them (hle_romfs_stream.c, dm/ios/tools/stream_server.py), for a phone without room for the whole game.
// Each image is a sparse file of its full size on the phone, filled a block at a time, so every reader keeps its descriptor, offsets and mappings: it only has to ask for a range first.
// Nothing here runs unless romfs_stream_start succeeded: the pointer below is NULL in every other build
#pragma once
#include <stdint.h>
#include <sys/types.h>
#include <unistd.h>

typedef struct {
    ssize_t (*read)(int fd, void *buf, size_t size, off_t off);   // pread, of a range fetched first
    int (*need)(int fd, uint64_t off, uint64_t size);             // the range is in the file when this returns 1 (for a mapping); 0 with errno set
} romfs_stream_ops;
__attribute__((weak)) const romfs_stream_ops *g_romfs_stream;   // weak: one variable for every file that includes this, defined without another source file to link
static inline ssize_t romfs_fd_pread(int fd, void *buf, size_t size, off_t off) { const romfs_stream_ops *s = g_romfs_stream; return s ? s->read(fd, buf, size, off) : pread(fd, buf, size, off); }
static inline int romfs_fd_need(int fd, uint64_t off, uint64_t size) { const romfs_stream_ops *s = g_romfs_stream; return s ? s->need(fd, off, size) : 1; }

#define ROMFS_STREAM_FILES 2      // 0: the game files' image, whose oldest blocks go when it passes DM_STREAM_MB; 1: the shader libraries' image, mapped by Metal, so its blocks stay
#define ROMFS_STREAM_PORT 27183   // on the phone's loopback address, which the computer reaches through usbmuxd
// Listens for the computer, waits up to wait_ms for it and sets the switches it sends. path[i]: where image i is kept; log: the file sent to the computer as it grows. 1 when the images can be opened
int romfs_stream_start(const char *const path[ROMFS_STREAM_FILES], const char *log, int port, int wait_ms);
