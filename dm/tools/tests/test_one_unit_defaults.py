"""Many graphics tests take nvn_mtl.m and hle_nvn.c into one unit. A weak default in nvn_mtl.m of a function that hle_nvn.c defines is then a second definition, which only a Mac's compiler
would say: such a default has to stand back while nvn_game_fps is renamed (those tests rename it before the include)."""
import re, unittest
from pathlib import Path

DM = Path(__file__).resolve().parents[2]; NVN = DM / 'gfx' / 'nvn'
WEAK = re.compile(r'__attribute__\(\(weak\)\)[^;={]*?\b(\w+)\([^;{]*\)\s*\{')


def standing(text):
    """The weak functions a unit has while nvn_game_fps is a macro: those not under #ifndef nvn_game_fps or the #else of its #ifdef"""
    out, stack = set(), []
    for line in text.split('\n'):
        m = re.match(r'\s*#\s*(ifdef|ifndef|if|else|elif|endif)\b\s*(\w*)', line)
        if m:
            if m[1] in ('ifdef', 'ifndef', 'if'): stack.append((m[2] == 'nvn_game_fps' and m[1] != 'if', m[1] == 'ifndef'))
            elif m[1] == 'else' and stack: stack[-1] = (stack[-1][0], not stack[-1][1])
            elif m[1] == 'endif' and stack: stack.pop()
        elif not any(ours and away for ours, away in stack): out.update(WEAK.findall(line))
    return out


class OneUnit(unittest.TestCase):
    def test_defaults_stand_back(self):
        own = '\n'.join(p.read_text(encoding='utf-8') for p in [NVN / 'hle_nvn.c', NVN / 'nvn_queue.inc'])
        twice = [n for n in standing((NVN / 'nvn_mtl.m').read_text(encoding='utf-8')) if n != 'nvn_game_fps' and re.search(r'(?m)^(?!static)[a-z][\w \*]*\b%s\([^;{]*\)\s*\{' % n, own)]
        self.assertEqual(twice, [], 'a default in nvn_mtl.m that hle_nvn.c defines too: put it under #ifndef nvn_game_fps')

    def test_tests_rename_it(self):
        for t in sorted((DM / 'gfx' / 'tests').glob('*.m')):
            s = t.read_text(encoding='utf-8'); a, b = s.find('#include "../nvn/nvn_mtl.m"'), s.find('#include "../nvn/hle_nvn.c"')
            if a >= 0 and b >= 0: self.assertRegex(s[:a], r'(?m)^#define nvn_game_fps ', t.name)

    def test_the_check_itself(self):
        w = '__attribute__((weak)) int f(void) { return 0; }'
        self.assertEqual(standing(w), {'f'}); self.assertEqual(standing('#ifndef nvn_game_fps\n%s\n#endif' % w), set())
        self.assertEqual(standing('#ifdef nvn_game_fps\nint f(void);\n#else\n%s\n#endif' % w), set()); self.assertEqual(standing('#ifdef nvn_game_fps\n%s\n#endif' % w), {'f'})


if __name__ == '__main__': unittest.main()
