"""Pictures of DLG Coach's own messages, from the app's real drawing calls.
    python3 harness/coach/render.py <font.ttf> <out folder>
Letter shapes are the font given, not the radio's.
"""
import os, sys
from PIL import Image, ImageDraw, ImageFont
import rig, measure

FONT, OUT = sys.argv[1], sys.argv[2]
sys.argv = sys.argv[:1]
HEIGHT = {0: 17, 1: 20, 2: 25, 3: 28, 4: 37, 5: 47}
S = 2
fonts = {k: ImageFont.truetype(FONT, int(h * S * 0.73)) for k, h in HEIGHT.items()}


def rgb(c):
    return tuple(int(c[i]) for i in (1, 2, 3))


def main():
    os.makedirs(OUT, exist_ok=True)
    W, H = 640, 360
    lua = rig.radio()
    lua.globals().pywidth = lambda t, f: (fonts[f].getlength(t) / S, HEIGHT[f])
    lua.execute(measure.DATA)
    src = open(os.path.join(rig.HERE, "render.lua"), encoding="utf-8").read()
    shots = lua.eval("function(src, ...) return assert(load(src, '@render.lua'))(...) end")(src, W, H)
    for n, s in enumerate(shots.values(), 1):
        im = Image.new("RGB", (W * S, H * S))
        d = ImageDraw.Draw(im)
        col, f = (255, 255, 255), 1
        for op in s[2].values():
            a = list(op.values())
            k, a = a[0], a[1:]
            if k == "color": col = rgb(a[0])
            elif k == "font": f = a[0]
            elif k == "drawText" and a[2][0] in "\u25b2\u25bc":     # not in most fonts
                x, y, z, up = a[0] * S, (a[1] + HEIGHT[f] / 2) * S, HEIGHT[f] * S / 4, a[2][0] == "\u25b2"
                d.polygon([(x, y + (z if up else -z)), (x + 2 * z, y + (z if up else -z)), (x + z, y - (z if up else -z))], fill=col)
                d.text((x + fonts[f].getlength(a[2][0]), y), a[2][1:], font=fonts[f], fill=col, anchor="lm")
            elif k == "drawText": d.text((a[0] * S, (a[1] + HEIGHT[f] / 2) * S), a[2], font=fonts[f], fill=col, anchor="lm")
            else:
                x, y, p, q = (v * S for v in a[:4])
                if k == "drawLine": d.line((x, y, p, q), fill=col, width=S)
                elif p > 0 and q > 0:
                    box = (x, y, x + p - 1, y + q - 1)
                    if k == "drawFilledRectangle": d.rectangle(box, fill=col)
                    else: d.rectangle(box, outline=col, width=int((a[4] if len(a) > 4 and a[4] else 1) * S))
        im.save(os.path.join(OUT, f"{n}.png"))
        print(n, s[1])


main()
