"""The iPhone test build's game files over USB: the phone's side (dm/host/hle_romfs_stream.c) and the computer's (dm/ios/tools/stream_server.py), both real, over this machine's loopback."""
import os
import random
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO / 'dm/ios/tools'))
import stream_server

CC = shutil.which('clang') or shutil.which('cc')
ENT = struct.Struct('<QQIHBB')


def image(path, sizes, seed):   # a small DMROMFS1 image: one folder of files with random contents
    r = random.Random(seed); names = b''; ents = []; at = 32
    with open(path, 'wb') as f:
        f.write(bytes(32)); f.seek(32)
        for i, n in enumerate(sizes):
            name = b'f%05d' % i; ents.append(ENT.pack(at, n, len(names), len(name), 1, 0)); names += name; f.write(r.randbytes(n)); at += n
        index = ENT.pack(1, len(sizes), 0, 0, 0, 0) + b''.join(ents) + names; f.write(index)
        f.seek(0); f.write(b'DMROMFS1' + struct.pack('<3Q', at, len(index), len(sizes) + 1))


class Pad:   # A and the left trigger with the stick up for a second, then the controller is unplugged
    def __init__(self): self.t = None
    def read(self):
        self.t = self.t or time.monotonic()
        return stream_server.pad_message(0x1000, 200, 0, (0, 32767, 0, 0)) if time.monotonic() - self.t < 1 else stream_server.PAD.pack(0, 0, 0, 0, 0, 0)


def free_port():
    with socket.socket() as s: s.bind(('127.0.0.1', 0)); return s.getsockname()[1]


@unittest.skipUnless(sys.platform != 'win32' and CC, 'needs a C compiler and POSIX sockets')
class RomfsStream(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory(); self.addCleanup(t.cleanup); self.d = Path(t.name); (self.d / 'phone').mkdir(); (self.d / 'logs').mkdir()
        image(self.d / 'game.img', [200_003] * 400, 1); image(self.d / 'shaders.img', [90_001] * 250, 2)   # 80 and 22 MB
        self.port = free_port(); self.said = []

    def build(self, *flags):
        exe = self.d / 't'
        r = subprocess.run([CC, '-O1', '-g', '-Wall', '-Wextra', '-Werror', '-Wno-unused-function', '-pthread', '-D_GNU_SOURCE', '-DSTREAM_AGE=1', *flags, '-o', str(exe),
                            str(REPO / 'dm/host/tests/t_romfs_stream.c'), str(REPO / 'dm/host/hle_romfs_stream.c')], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr); return exe

    def server(self, mb, game='game.img', drop=0):
        sv = stream_server.Server([str(self.d / game), str(self.d / 'shaders.img')], f'DM_STREAM_MB={mb}\nDM_STREAM_TEST=a=b\nPATH_FROM_SERVER=1', str(self.d / 'logs'), ('127.0.0.1', self.port), self.said.append, Pad())
        sv.drop_every = drop; sv.start(); self.addCleanup(sv.stop.set); return sv

    def run_phone(self, exe, seconds, game='game.img'):
        r = subprocess.run([str(exe), str(self.d / 'phone'), str(self.port), str(self.d / game), str(self.d / 'shaders.img'), str(seconds)], capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr[-3000:]); self.assertNotIn('ThreadSanitizer', r.stderr); return r

    def test_same_bytes_with_a_small_copy_and_a_bad_cable(self):
        exe = self.build(); sv = self.server(16, drop=37)   # every 37th answer is cut in half and its connection closed
        r = self.run_phone(exe, 11)
        self.assertIn('OK', r.stdout); self.assertGreater(sv.sent, 110e6, 'more than the image: blocks went and came back')
        if sys.platform == 'darwin':
            self.assertIn('of the oldest game files dropped', r.stderr); self.assertLess(float(re.search(r'kept_mb=([\d.]+)', r.stdout)[1]), 75)
        logs = [p.read_bytes() for p in (self.d / 'logs').iterdir()]
        self.assertIn(b'first line\nlast line\n', logs)

    def test_second_start_fetches_little_and_another_version_starts_over(self):
        exe = self.build(); sv = self.server(1000); self.run_phone(exe, 8); first = sv.sent
        self.assertGreater(first, 90e6)
        sv.stop.set(); time.sleep(1); sv = self.server(1000); self.run_phone(exe, 3)
        self.assertLess(sv.sent, 8e6, 'the map was kept')
        sv.stop.set(); time.sleep(1); image(self.d / 'game2.img', [200_003] * 400, 3); sv = self.server(1000, 'game2.img'); self.run_phone(exe, 8, 'game2.img')
        self.assertGreater(sv.sent, 70e6)

    @unittest.skipUnless(sys.platform == 'darwin', 'the Mac jobs have the thread sanitizer')
    def test_threads(self):
        self.server(16, drop=53); self.assertIn('OK', self.run_phone(self.build('-fsanitize=thread'), 10).stdout)

    def test_no_computer(self):
        exe = self.build(); t0 = time.time()
        r = subprocess.run([str(exe), str(self.d / 'phone'), str(self.port), str(self.d / 'game.img'), str(self.d / 'shaders.img'), '1'], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 3); self.assertLess(time.time() - t0, 12)


class ServerFiles(unittest.TestCase):
    def test_buttons_by_position(self):
        u = stream_server.PAD.unpack
        self.assertEqual(u(stream_server.pad_message(0x1000 | 0x8000 | 0x10, 0, 255, (-32768, 5, 0, 0))), (1, 1 << 1 | 1 << 2 | 1 << 10 | 1 << 9, -32767, 5, 0, 0))
        self.assertEqual(sorted(stream_server.XINPUT.values()), sorted(1 << i for i in range(16) if i not in (8, 9)))

    def test_image_id(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, 'a.img'); image(p, [1000, 5], 4); size, i = stream_server.image_id(p)
            self.assertEqual(size, os.path.getsize(p)); self.assertEqual(stream_server.image_id(p), (size, i))
            with open(p, 'ab') as f: f.write(b'x')
            with self.assertRaises(SystemExit): stream_server.image_id(p)


if __name__ == '__main__': unittest.main()
