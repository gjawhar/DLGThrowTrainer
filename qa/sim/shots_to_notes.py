"""Puts small copies of the simulator screenshots into the job's annotations.

Each annotation holds at most 4096 characters and a step at most 10, so call it with
two screenshots per workflow step. The QA cloud session can read check-run annotations but not artifact downloads,
so each screenshot is shrunk, base64-encoded and split across notices titled
"shot <name> <i>/<n>". qa/sim/notes_to_shots.py puts them back together.
    python3 qa/sim/shots_to_notes.py qa-sim-out/X20RS/04-wingman-full_screen.png ...
"""
import base64, glob, io, os, sys

from PIL import Image

CHUNK = 4000          # GitHub cuts an annotation message at 4096 characters
BUDGET = max(1, 10 // max(1, len(sys.argv) - 1))   # notes per shot, so the step stays within 10
for path in sys.argv[1:]:              # GitHub keeps 10 annotations per step: two shots per call
    if not os.path.exists(path):              # the OCR framework prefixes its names: match by stem
        stem = os.path.basename(path).rsplit(".", 1)[0]
        hits = sorted(glob.glob("**/*%s*.png" % stem, recursive=True))
        if not hits:
            print("::notice title=shot missing::" + path)
            continue
        path = hits[-1]
    im = Image.open(path).convert("RGB")
    im = im.resize((im.width // 2, im.height // 2))
    for q in (55, 45, 35, 28, 22, 16):       # a busy screen (a full table) needs a lower quality to fit
        buf = io.BytesIO()
        im.save(buf, "JPEG", quality=q)
        data = base64.b64encode(buf.getvalue()).decode()
        if len(data) <= BUDGET * CHUNK:
            break
    parts = [data[i:i + CHUNK] for i in range(0, len(data), CHUNK)]
    name = os.path.basename(path).rsplit(".", 1)[0]
    for i, p in enumerate(parts, 1):
        print("::notice title=shot %s %d/%d::%s" % (name, i, len(parts), p))
