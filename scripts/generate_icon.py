"""Draws the SignDeck icon (a stack of app cards with a signature seal) -> AppIcon-1024.png."""
import os
from PIL import Image, ImageDraw, ImageFilter

OUT = os.path.join(os.path.dirname(__file__), "..", "SignDeck", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
S = 2048
top, bot = (40, 52, 120), (110, 60, 230)
grad = Image.linear_gradient("L").resize((S, S))
img = Image.composite(Image.new("RGB", (S, S), bot), Image.new("RGB", (S, S), top), grad).convert("RGBA")
glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
ImageDraw.Draw(glow).ellipse([S * .05, -S * .2, S * .95, S * .5], fill=(255, 255, 255, 60))
img = Image.alpha_composite(img, glow.filter(ImageFilter.GaussianBlur(200)))

# stacked cards (the "deck")
for i, (angle, alpha) in enumerate(((-14, 120), (-6, 180), (2, 255))):
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.rounded_rectangle([S * .27, S * .22, S * .73, S * .74], int(S * .07), fill=(255, 255, 255, alpha))
    layer = layer.rotate(angle, center=(S / 2, S * .52), resample=Image.BICUBIC)
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    shadow.paste((20, 10, 60, 110), mask=layer.split()[3])
    img = Image.alpha_composite(img, shadow.filter(ImageFilter.GaussianBlur(45)))
    img = Image.alpha_composite(img, layer)

d = ImageDraw.Draw(img)
# signature stroke on the top card
pts = []
import math
for k in range(0, 101):
    t = k / 100
    x = S * (.34 + .32 * t)
    y = S * (.47 + .05 * math.sin(t * math.pi * 3.2) - .03 * t)
    pts.append((x, y))
d.line(pts, fill=(90, 60, 220, 255), width=int(S * .022), joint="curve")
# seal
cx, cy, r = S * .64, S * .66, S * .12
d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(46, 204, 113, 255))
d.line([(cx - r * .45, cy + r * .02), (cx - r * .1, cy + r * .38), (cx + r * .5, cy - r * .35)], fill=(255, 255, 255, 255), width=int(S * .028), joint="curve")
img = img.convert("RGB").resize((1024, 1024), Image.LANCZOS)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
img.save(OUT, "PNG")
print("wrote", OUT)
