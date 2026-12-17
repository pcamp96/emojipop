"""Draws the EmojiPop icon (a sideways colon-smile on a warm tile) into assets/emojipop.ico."""
import math, sys
from pathlib import Path
from PIL import Image, ImageDraw

S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)
d.rounded_rectangle([40, 40, S - 40, S - 40], radius=230, fill=(255, 196, 46, 255))
ink = (58, 38, 0, 255)
r = 74
for cy in (380, 644):
    d.ellipse([330 - r, cy - r, 330 + r, cy + r], fill=ink)
# ")" arc
cx, cy, rad, w = 420, 512, 300, 92
pts_outer, pts_inner = [], []
for i in range(61):
    a = math.radians(-58 + 116 * i / 60)
    pts_outer.append((cx + (rad + w / 2) * math.cos(a), cy + (rad + w / 2) * math.sin(a)))
    pts_inner.append((cx + (rad - w / 2) * math.cos(a), cy + (rad - w / 2) * math.sin(a)))
d.polygon(pts_outer + pts_inner[::-1], fill=ink)
for a in (-58, 58):
    a = math.radians(a)
    x, y = cx + rad * math.cos(a), cy + rad * math.sin(a)
    d.ellipse([x - w / 2, y - w / 2, x + w / 2, y + w / 2], fill=ink)

out = Path(sys.argv[1])
img.save(out, sizes=[(s, s) for s in (16, 20, 24, 32, 40, 48, 64, 128, 256)])
img.resize((256, 256), Image.LANCZOS).save(out.with_suffix(".png"))
