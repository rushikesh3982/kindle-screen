#!/usr/bin/env python3
"""Save what the Kindle's screen shows now as a PNG (half size). Usage: kshot.py OUT.png"""
import base64, gzip, os, struct, subprocess, sys, zlib
HERE = os.path.dirname(os.path.abspath(__file__))
out = subprocess.run([sys.executable, "-I", os.path.join(HERE, "kctl.py"), "--timeout", "60",
                      "dd if=/dev/fb0 bs=1088 count=1448 2>/dev/null | gzip -c | base64"],
                     capture_output=True, text=True, check=True).stdout
raw = gzip.decompress(base64.b64decode(out[:out.rfind("[exit")].strip()))
W, H, S = 1072, 1448, 1088
rows = [bytes(raw[y * S:y * S + W:2]) for y in range(0, H, 2)]
data = b"".join(b"\x00" + r for r in rows)
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", W // 2, H // 2, 8, 0, 0, 0, 0))
                              + chunk(b"IDAT", zlib.compress(data)) + chunk(b"IEND", b""))
print("saved", sys.argv[1])
