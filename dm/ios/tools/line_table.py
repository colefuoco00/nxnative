#!/usr/bin/env python3
"""The app's line table for the graphics sources, for reading DM_CPU_SAMPLE's places away from the Mac that built it (dm/tools/prof_log.py).
Usage: line_table.py <app executable> <out.tsv.gz>   One row where the source line changes: offset in the image (hex), file, line, discriminator; a row with no file ends a function."""
import gzip
import re
import subprocess
import sys
import tempfile
from pathlib import Path

UNITS = ('nvn_mtl.m', 'hle_nvn.c', 'nvn_owner.m', 'nvn_dirty.c', 'nvn_tex.c', 'nvn_draw.c')
ROW = re.compile(r'^0x([0-9a-f]+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)(.*)$')
NAME = re.compile(r'^\s*name:\s+"(.*)"')
FILE = re.compile(r'^\s*file_names\[\s*(\d+)\]:')


def rows(lines, base):
    """(offset, file, line, discriminator) of the units in UNITS, from dwarfdump --debug-line's text"""
    files, at, keep, last = {}, None, False, None
    for line in lines:
        if line.startswith('debug_line['):
            files, at, keep, last = {}, None, False, None
            continue
        m = FILE.match(line)
        if m:
            at = int(m[1])
            continue
        m = NAME.match(line)
        if m and at is not None:
            files[at] = m[1].rsplit('/', 1)[-1]
            keep = keep or files[at] in UNITS
            at = None
            continue
        if not keep:
            continue
        m = ROW.match(line)
        if not m:
            continue
        off = int(m[1], 16) - base
        if 'end_sequence' in m[7]:
            last = None
            yield off, '', 0, 0
            continue
        row = (files.get(int(m[4]), '?'), int(m[2]), int(m[6]))
        if row != last:
            last = row
            yield (off, *row)


def main(app, out):
    with tempfile.TemporaryDirectory() as d:
        sym = Path(d) / 'app.dSYM'
        subprocess.run(['xcrun', 'dsymutil', '-o', str(sym), app], check=True)
        text = subprocess.Popen(['xcrun', 'dwarfdump', '--debug-line', str(sym)], stdout=subprocess.PIPE, text=True, errors='replace')
        table = sorted(set(rows(text.stdout, 0x100000000)))
        if text.wait():
            sys.exit('dwarfdump failed')
    with gzip.open(out, 'wt', compresslevel=9) as f:
        for off, name, line, disc in table:
            f.write(f'{off:x}\t{name}\t{line}\t{disc}\n')
    print(f'{out}: {len(table)} rows, {Path(out).stat().st_size / 1e6:.1f} MB')
    if len(table) < 1000:
        sys.exit('the line table is nearly empty: does the build keep its DWARF?')


if __name__ == '__main__':
    main(*sys.argv[1:3])
