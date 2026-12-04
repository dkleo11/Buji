import os, sys, json
from PIL import Image, ImageDraw, ImageFont
ROOT = os.path.dirname(os.path.abspath(__file__))
DS = os.path.join(ROOT, sys.argv[1] if len(sys.argv) > 1 else "fabric_ds2")
OUT = os.path.join(ROOT, sys.argv[2] if len(sys.argv) > 2 else "sheets"); os.makedirs(OUT, exist_ok=True)
COLS, ROWS, CELL = 8, 8, 150
PER = COLS * ROWS
font = ImageFont.truetype("/System/Library/Fonts/Helvetica.ttc", 18)
manifest = {}
for cls in sorted(os.listdir(DS)):
    files = sorted(f for f in os.listdir(os.path.join(DS, cls)) if f.endswith(".jpg"))
    for s in range(0, len(files), PER):
        chunk = files[s:s + PER]
        sheet = Image.new("RGB", (COLS * CELL, ROWS * CELL), (255, 255, 255))
        d = ImageDraw.Draw(sheet)
        for i, f in enumerate(chunk):
            try:
                im = Image.open(os.path.join(DS, cls, f)).convert("RGB")
            except Exception: continue
            im.thumbnail((CELL, CELL))
            x, y = (i % COLS) * CELL, (i // COLS) * CELL
            sheet.paste(im, (x, y))
            idx = s + i + 1
            d.rectangle([x, y, x + 40, y + 22], fill=(0, 0, 0))
            d.text((x + 3, y + 1), str(idx), fill=(255, 255, 0), font=font)
        name = f"{cls}_{s // PER + 1}.png"
        sheet.save(os.path.join(OUT, name))
        manifest[name] = {"cls": cls, "start": s + 1, "files": chunk}
json.dump(manifest, open(os.path.join(OUT, "manifest.json"), "w"), indent=1)
print(len(manifest), "sheets")
