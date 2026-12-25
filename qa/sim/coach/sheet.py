"""Puts screenshots into the job's notes (the cloud can read those, not the
downloads): a sheet of up to four per call, split over at most ten notes.
    python3 qa/sim/coach/sheet.py <name> <a.png> [b.png ...]
"""
import base64, io, os, sys
from PIL import Image

name, paths = sys.argv[1], [p for p in sys.argv[2:] if os.path.exists(p)]
if not paths: sys.exit(print("::notice title=sheet %s::nothing" % name))
im = [Image.open(p).convert("RGB").resize((560, 336), Image.LANCZOS) for p in paths[:4]]
sheet = Image.new("RGB", (560 * min(2, len(im)), 336 * ((len(im) + 1) // 2)))
for i, x in enumerate(im): sheet.paste(x, ((i % 2) * 560, (i // 2) * 336))
for q in range(70, 5, -5):
    b = io.BytesIO(); sheet.save(b, "WEBP", quality=q, method=6)
    t = base64.b64encode(b.getvalue()).decode()
    if len(t) <= 40000: break
parts = [t[i:i + 4000] for i in range(0, len(t), 4000)]
for i, p in enumerate(parts, 1): print("::notice title=sheet %s %d/%d::%s" % (name, i, len(parts), p))
