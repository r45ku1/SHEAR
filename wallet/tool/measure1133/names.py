#!/usr/bin/env python3
"""names.py <app.so with symbols> <published libapp.so> <address>...: the functions at the addresses of an Android record.

A build in another folder puts the same functions a few bytes away. So each address is looked for in ours by the
machine code around it (40 instructions, with the parts that name another place masked), and the share of instructions
that agree is told, with the best share at any other place. A name with a low share is no name."""
import bisect, struct, sys


def sections(d):
    off, n, names_at = struct.unpack('<Q', d[40:48])[0], *struct.unpack('<HH', d[60:64])
    raw = [struct.unpack('<IIQQQQIIQQ', d[off + 64 * i:off + 64 * i + 64]) for i in range(n)]
    strs = d[raw[names_at][4]:raw[names_at][4] + raw[names_at][5]]
    return {strs[s[0]:strs.index(b'\0', s[0])].decode(): s for s in raw}


def body(d, s):
    return d[s[4]:s[4] + s[5]]


def build_id(d):
    i = d.index(b'GNU\0')
    return d[i + 4:i + 4 + struct.unpack('<I', d[i - 8:i - 4])[0]].hex()


ours, theirs = (open(p, 'rb').read() for p in sys.argv[1:3])
a, b = sections(ours), sections(theirs)
print('build ids', build_id(ours), build_id(theirs))
x, y = body(ours, a['.text']), body(theirs, b['.text'])
base = a['.text'][3]
assert base == b['.text'][3]


def masked(w):
    if w & 0x7c000000 == 0x14000000:  # b, bl
        return w & 0xfc000000
    if w & 0x1f000000 == 0x11000000:  # add, sub with a number (page of a pool entry)
        return w & 0xffc003ff
    if w & 0x3b000000 == 0x39000000:  # ldr, str with an offset
        return w & 0xffc003ff
    if w & 0xff000010 == 0x54000000 or w & 0x7e000000 == 0x34000000:  # branches on a condition
        return w & 0xff00001f
    return w


def words(d, at, n):
    return [masked(v) for v in struct.unpack(f'<{n}I', d[at:at + 4 * n])]


ALL = words(x, 0, len(x) // 4)
WHERE = {}
want_at = {int(t, 16) for t in sys.argv[3:] if t != '-'}
for pc in want_at:
    w = words(y, pc - base - 80, 40)
    for k in range(37):
        WHERE.setdefault(tuple(w[k:k + 4]), [])
for i in range(len(ALL) - 3):
    hit = WHERE.get((ALL[i], ALL[i + 1], ALL[i + 2], ALL[i + 3]))
    if hit is not None:
        hit.append(i)


def place(pc):
    """The place in ours that holds the code at pc of theirs: (address, share, best share elsewhere)."""
    want = words(y, pc - base - 80, 40)
    starts = {i - k for k in range(37) for i in WHERE[tuple(want[k:k + 4])] if i >= k}
    found = sorted(((sum(p == q for p, q in zip(want, ALL[i:i + 40])) / 40, i) for i in starts), reverse=True)
    if not found:
        return pc, 0.0, 0.0
    return base + 4 * found[0][1] + 80, found[0][0], found[1][0] if len(found) > 1 else 0.0


sym, strs = body(ours, a['.symtab']), body(ours, a['.strtab'])
funcs = []
for i in range(0, len(sym), 24):
    name, info, _, _, value, size = struct.unpack('<IBBHQQ', sym[i:i + 24])
    if info & 15 == 2 and value:
        funcs.append((value, size, strs[name:strs.index(b'\0', name)].decode()))
funcs.sort()
starts = [f[0] for f in funcs]
for text in sys.argv[3:]:
    if text == '-':
        print('--')
        continue
    pc = int(text, 16)
    at, share, other = place(pc)
    v, size, name = funcs[bisect.bisect_right(starts, at) - 1]
    print(text, name, f'+{at - v} of {size}', f'moved {at - pc}', f'agrees {share:.0%}, next best {other:.0%}')
