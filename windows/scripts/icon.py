"""Draws the Mac icon for Windows: python3 scripts/icon.py assets (needs Pillow)"""
import sys
from PIL import Image, ImageDraw

def draw(n):
    k = 4096 // n if n > 16 else 64; s = n * k; im = Image.new("RGBA", (s, s)); d = ImageDraw.Draw(im)
    # Windows icons fill their square, so the Mac's outer margin is cut from 10% to 2%.
    u = lambda v: (v - .5) * 1.2 * s + s / 2
    d.rounded_rectangle((u(.1), u(.1), u(.9), u(.9)), .216 * s, "#F5F5F3", "#D9D9D3", max(k, int(s * .01)))
    for y, w, c, h in [(.67, .30, "#A74C49", .06), (.57, .42, "#A74C49", .06), (.485, .52, "#1D1D1F", .03), (.37, .46, "#287653", .06), (.27, .34, "#287653", .06)]:
        d.rounded_rectangle((u(.76 - w), u(1 - y - h), u(.76), u(1 - y)), h * .6 * s, c)
    return im.resize((n, n), Image.LANCZOS)
sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]; a = [draw(n) for n in sizes]
a[-1].save(sys.argv[1] + "/icon.ico", sizes=[(n, n) for n in sizes], append_images=a[:-1]); a[-1].save(sys.argv[1] + "/icon.png")
