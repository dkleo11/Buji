import os, sys
from PIL import Image, ImageDraw, ImageFont
ROOT = os.path.dirname(os.path.abspath(__file__))
DS = os.path.join(ROOT, "fabric_ds")
classes = sorted(os.listdir(DS))
CELL, COLS = 220, 7
rows = len(classes)
sheet = Image.new("RGB", (COLS * CELL + 90, rows * (CELL + 22)), (250, 250, 250))
d = ImageDraw.Draw(sheet)
try: font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 16)
except: font = ImageFont.load_default()
for r, cls in enumerate(classes):
    y = r * (CELL + 22)
    d.text((6, y + CELL // 2 - 10), cls, fill=(20, 20, 20), font=font)
    files = sorted(os.listdir(os.path.join(DS, cls)))
    for c, f in enumerate(files):
        try:
            im = Image.open(os.path.join(DS, cls, f)).convert("RGB"); im.thumbnail((CELL, CELL))
        except Exception: continue
        x = 90 + c * CELL
        sheet.paste(im, (x, y + 10))
        d.text((x + 2, y + CELL - 6), f"{c+1}", fill=(200, 30, 30), font=font)
out = os.path.join(ROOT, "contact.png"); sheet.save(out); print(out, sheet.size)
