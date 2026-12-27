#!/usr/bin/env python3
"""Where the graphics threads spent their CPU time, from the [prof] lines of a log (DM_CPU_SAMPLE, dm/host/hle_thread.c).
Usage: prof_log.py <log> <app executable> [<DmIOS-lines.tsv.gz>] [--from <frame>] [--to <frame>] [--lines <function>]
The functions with their share of each thread's samples (own: in the function itself; lib: in a system library it called); with a line table also the hottest source lines, of the
whole program or, with --lines, of one function."""
import argparse
import bisect
import collections
import gzip
import re
import struct

PLACE = re.compile(r'([reRE])([0-9a-f]+)(?:\*(\d+))?')
THREAD = {'r': 'queue replay', 'e': 'encode'}


def symbols(path):
    """(offsets, names) of the functions in the executable's __TEXT, by address"""
    data = open(path, 'rb').read()
    ncmds = struct.unpack_from('<I', data, 16)[0]
    at, base, text, found = 32, 0, 0, {}
    for _ in range(ncmds):
        cmd, size = struct.unpack_from('<II', data, at)
        if cmd == 0x19 and data[at + 8:at + 24].rstrip(b'\0') == b'__TEXT':
            base, text = struct.unpack_from('<QQ', data, at + 24)
        elif cmd == 2:
            symoff, nsyms, stroff, _ = struct.unpack_from('<IIII', data, at + 8)
            for i in range(nsyms):
                name, kind, _sect, _desc, value = struct.unpack_from('<IBBHQ', data, symoff + 16 * i)
                if kind & 0xe0 or kind & 0x0e != 0x0e or not base <= value < base + text:   # stabs, undefined symbols, data
                    continue
                end = data.index(b'\0', stroff + name)
                found.setdefault(value - base, data[stroff + name:end].decode('utf-8', 'replace').removeprefix('_'))
        at += size
    offs = sorted(found)
    return offs, [found[o] for o in offs]


def samples(path, first, last):
    """{(thread, in a library, offset): count}, the lines of the [prof] blocks between two frames"""
    out, inside = collections.Counter(), False
    for line in open(path, encoding='utf-8', errors='replace'):
        if '[prof]' not in line:
            continue
        m = re.search(r'\[prof\] frame (\d+):', line)
        if m:
            inside = first <= int(m[1]) <= last
        elif inside and '[prof] at ' in line:
            for t, off, n in PLACE.findall(line.split('[prof] at ', 1)[1]):
                out[t.lower(), t.isupper(), int(off, 16)] += int(n or 1)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('log')
    ap.add_argument('app')
    ap.add_argument('table', nargs='?')
    ap.add_argument('--from', dest='first', type=int, default=0)
    ap.add_argument('--to', dest='last', type=int, default=1 << 62)
    ap.add_argument('--lines')
    ap.add_argument('--top', type=int, default=40)
    a = ap.parse_args()
    seen, (offs, names) = samples(a.log, a.first, a.last), symbols(a.app)
    table = []
    if a.table:
        with gzip.open(a.table, 'rt') as f:
            table = [(int(x[0], 16), x[1], int(x[2])) for x in (row.rstrip('\n').split('\t') for row in f)]
    starts = [row[0] for row in table]
    for t, title in THREAD.items():
        total = sum(n for (k, _, _), n in seen.items() if k == t)
        if not total:
            continue
        own, lib, lines = collections.Counter(), collections.Counter(), collections.Counter()
        for (k, sys, off), n in seen.items():
            if k != t:
                continue
            at = off - 4 if sys else off   # a return address: the call before it
            i = bisect.bisect_right(offs, at) - 1
            name = names[i] if i >= 0 else '?'
            (lib if sys else own)[name] += n
            j = bisect.bisect_right(starts, at) - 1
            if j >= 0 and table[j][1] and (not a.lines or a.lines == name):
                lines[name, table[j][1], table[j][2]] += n
        print(f'{title}: {total} samples\n   all   own   lib  function')
        both = own + lib
        for name, n in both.most_common(a.top):
            print(f'{100 * n / total:6.1f}{100 * own[name] / total:6.1f}{100 * lib[name] / total:6.1f}  {name}')
        for (name, file, line), n in lines.most_common(a.top):
            print(f'{100 * n / total:6.2f}  {file}:{line}  ({name})')


if __name__ == '__main__':
    main()
