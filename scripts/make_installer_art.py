"""Draws the installer's side and corner images from the app icon."""
from pathlib import Path
from PIL import Image

root = Path(__file__).resolve().parent.parent
icon = Image.open(root / "assets" / "emojipop.png").convert("RGBA")

# Side panel on the first/last pages: warm tile color with the icon.
side = Image.new("RGB", (410, 797), (255, 196, 46))
mark = icon.resize((220, 220), Image.LANCZOS)
plate = Image.new("RGBA", mark.size, (255, 196, 46, 255))
plate.alpha_composite(mark)
side.paste(plate.convert("RGB"), ((410 - 220) // 2, 230))
side.save(root / "installer" / "wizard-side.bmp")

# Small image in the top-right corner of inner pages, white background.
small = Image.new("RGBA", (138, 138), (255, 255, 255, 255))
small.alpha_composite(icon.resize((122, 122), Image.LANCZOS), (8, 8))
small.convert("RGB").save(root / "installer" / "wizard-small.bmp")
