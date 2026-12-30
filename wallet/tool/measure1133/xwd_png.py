"""xwd_png.py <in.xwd> <out.png>: a picture of the virtual screen (24 or 32 bits a dot) as a PNG.
xwd_png.py <in.xwd> <x> <y>: the red, green and blue of one dot of it."""
import struct, sys, zlib

d = open(sys.argv[1], 'rb').read()
h = struct.unpack('>25I', d[:100])
size, width, height, order, bits, line, colors = h[0], h[4], h[5], h[7], h[11], h[12], h[19]
if bits != 32:
    sys.exit(f'{bits} bits a dot')
at, rows = size + colors * 12, []
if len(sys.argv) == 4:
    dot = d[at + int(sys.argv[3]) * line + int(sys.argv[2]) * 4:][:4]
    print(*(dot[2::-1] if order == 0 else dot[1:]))
    sys.exit()
for y in range(height):
    row = d[at + y * line:at + y * line + width * 4]
    r, g, b = (row[2::4], row[1::4], row[0::4]) if order == 0 else (row[1::4], row[2::4], row[3::4])
    out = bytearray(width * 3)
    out[0::3], out[1::3], out[2::3] = r, g, b
    rows.append(b'\0' + bytes(out))


def chunk(kind, body):
    return struct.pack('>I', len(body)) + kind + body + struct.pack('>I', zlib.crc32(kind + body))


open(sys.argv[2], 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(b''.join(rows), 6)) + chunk(b'IEND', b''))
