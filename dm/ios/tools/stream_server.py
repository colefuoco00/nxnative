"""Feed a test build of the iPhone app its game files over USB (dm/host/hle_romfs_stream.c), and keep the log it sends back.

    python dm/ios/tools/stream_server.py --romfs RomFS.img --shaders b-<chain>.img [--env switches.txt] [--logs folder]

Start it before the app and leave it running: it connects whenever the app opens. Needs Apple's device service, which iTunes or Apple Devices installs on Windows and macOS has;
--tcp HOST:PORT connects without it (the tests). Only the files named here are read, and only through connections this program opens itself."""
import argparse
import hashlib
import os
import plistlib
import socket
import struct
import sys
import threading
import time

PORT, DATA = 27183, 4   # hle_romfs_stream.c: ROMFS_STREAM_PORT; its pool holds 8
HELLO, ACK, REQ = struct.Struct('<8sII4Q'), struct.Struct('<IIQ'), struct.Struct('<IIQ')
MAX_LEN = 32 * (128 << 10)


def recv_exact(s, n):
    out = bytearray()
    while len(out) < n:
        b = s.recv(n - len(out))
        if not b: raise ConnectionError('closed')
        out += b
    return bytes(out)


def image_id(path):
    """The image's size and an ID of its version: its header, index and date (reading all of a 26 GB file would take minutes)."""
    st = os.stat(path)
    with open(path, 'rb') as f:
        head = f.read(32)
        if head[:8] != b'DMROMFS1': raise SystemExit(f'{path} is not a game image')
        at, size = struct.unpack_from('<2Q', head, 8)
        if at + size != st.st_size: raise SystemExit(f'{path} is not complete')
        f.seek(at)
        h = hashlib.sha256(head + f.read(size) + struct.pack('<q', st.st_mtime_ns))
    return st.st_size, int.from_bytes(h.digest()[:8], 'little')


def usbmux(msg):
    """One request to Apple's device service: its answer and the connection, which after an accepted Connect is the phone's."""
    if sys.platform == 'win32': s = socket.create_connection(('127.0.0.1', 27015), 5)
    else:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(5); s.connect('/var/run/usbmuxd')
    try:
        s.settimeout(5)
        body = plistlib.dumps({'ClientVersionString': 'stream_server', 'ProgName': 'stream_server', 'kLibUSBMuxVersion': 3, **msg})
        s.sendall(struct.pack('<4I', 16 + len(body), 1, 8, 1) + body)
        return plistlib.loads(recv_exact(s, struct.unpack('<4I', recv_exact(s, 16))[0] - 16)), s
    except BaseException:
        s.close(); raise


def phone_socket(port):
    answer, s = usbmux({'MessageType': 'ListDevices'}); s.close()
    for d in answer.get('DeviceList', []):
        if d['Properties'].get('ConnectionType') != 'USB': continue   # not one paired over Wi-Fi
        answer, s = usbmux({'MessageType': 'Connect', 'DeviceID': d['DeviceID'], 'PortNumber': socket.htons(port)})
        if answer.get('Number') == 0: return s
        s.close()   # 3: the app is not open
    return None


class Server:
    def __init__(self, files, env='', logs='.', tcp=None, say=print):
        self.files, self.logs, self.tcp, self.say = files, logs, tcp, say
        self.env = env.encode(); self.ids = [image_id(p) for p in files]
        self.lock, self.stop = threading.Lock(), threading.Event()
        self.up = self.sent = self.requests = 0; self.drop_every = 0   # drop_every: the tests' unplugged cable

    def connect(self, kind):
        if self.tcp: s = socket.create_connection(self.tcp, 5)
        else: s = phone_socket(PORT)
        if not s: return None, 0
        try:
            s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1) if s.family != getattr(socket, 'AF_UNIX', None) else None
            s.settimeout(15)
            s.sendall(HELLO.pack(b'DMSTRM1\0', kind, len(self.env), *(i[0] for i in self.ids), *(i[1] for i in self.ids)) + self.env)
            ok, _, run = ACK.unpack(recv_exact(s, ACK.size))
            if not ok: self.say('The app on the phone has other game files open. Close it and open it again.'); s.close(); return None, 0
            s.settimeout(None)
            return s, run
        except BaseException:
            s.close(); raise

    def data(self, s):
        files = [open(p, 'rb', buffering=0) for p in self.files]; buf = memoryview(bytearray(MAX_LEN))
        try:
            while not self.stop.is_set():
                f, n, off = REQ.unpack(recv_exact(s, REQ.size))
                if f >= len(files) or not 0 < n <= MAX_LEN or off + n > self.ids[f][0]: raise ConnectionError('a request outside the files')
                files[f].seek(off); at = 0
                while at < n:
                    r = files[f].readinto(buf[at:n])
                    if not r: raise ConnectionError('the file ended early')
                    at += r
                with self.lock: self.requests += 1; self.sent += n; drop = self.drop_every and self.requests % self.drop_every == 0
                if drop: s.sendall(buf[:n // 2]); return
                s.sendall(buf[:n])
        finally:
            for f in files: f.close()

    def log(self, s, run):
        path = os.path.join(self.logs, time.strftime('phone-%Y%m%d-%H%M%S.txt', time.localtime(run)))
        self.say(f'Log: {path}')
        with open(path, 'wb') as f:   # the phone sends it from its start on every connection
            while not self.stop.is_set():
                n = struct.unpack('<I', recv_exact(s, 4))[0]
                if n > 1 << 20: raise ConnectionError('not a log')
                if n: f.write(recv_exact(s, n)); f.flush()

    def worker(self, kind):
        while not self.stop.is_set():
            s = None
            try:
                s, run = self.connect(kind)
                if s:
                    with self.lock:
                        self.up += 1
                        if self.up == 1: self.say('The phone is connected.')
                    try: self.log(s, run) if kind else self.data(s)
                    finally:
                        with self.lock:
                            self.up -= 1
                            if not self.up and not self.stop.is_set(): self.say('The app closed or the cable is out. Waiting for it.')
            except (OSError, struct.error, plistlib.InvalidFileException): pass   # the app is closed, the cable out or the device service starting: try again
            finally:
                if s: s.close()
            self.stop.wait(0.05 if self.tcp else 0.4)

    def start(self):
        self.threads = [threading.Thread(target=self.worker, args=(int(i == DATA),), daemon=True) for i in range(DATA + 1)]
        for t in self.threads: t.start()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n', 1)[0])
    ap.add_argument('--romfs', required=True); ap.add_argument('--shaders', required=True)
    ap.add_argument('--env', help='a file of switches for the run, one KEY=VALUE per line'); ap.add_argument('--logs', default='.'); ap.add_argument('--tcp')
    a = ap.parse_args(); env = ''
    if a.env:
        with open(a.env, encoding='utf-8') as f: env = '\n'.join(x.strip() for x in f if x.strip() and not x.startswith('#'))
    os.makedirs(a.logs, exist_ok=True)
    tcp = (a.tcp.rsplit(':', 1)[0], int(a.tcp.rsplit(':', 1)[1])) if a.tcp else None
    sv = Server([a.romfs, a.shaders], env, a.logs, tcp); sv.start()
    print('Ready. Open the test app on the phone. Ctrl+C here ends it.', flush=True)
    last = -1
    try:
        while True:
            time.sleep(5)
            if sv.up and sv.sent != last: last = sv.sent; print(f'  {sv.sent / 1e9:.2f} GB sent', flush=True)
    except KeyboardInterrupt: sv.stop.set()


if __name__ == '__main__': main()
