# Draws the addon icon: a simple, flat, original troll-like face behind a red "no" circle with an X.
from PIL import Image, ImageDraw
S = 512
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)
skin, line, tusk = (70, 140, 110), (25, 45, 35), (240, 235, 210)
# ears
d.polygon([(160, 240), (40, 170), (160, 300)], fill=skin, outline=line, width=8)
d.polygon([(352, 240), (472, 170), (352, 300)], fill=skin, outline=line, width=8)
# head
d.ellipse((140, 110, 372, 420), fill=skin, outline=line, width=8)
# eyes: plain slits
d.line((190, 250, 235, 262), fill=line, width=14)
d.line((322, 250, 277, 262), fill=line, width=14)
# mouth and two tusks
d.line((200, 350, 312, 350), fill=line, width=10)
d.polygon([(205, 352), (215, 295), (230, 352)], fill=tusk, outline=line, width=5)
d.polygon([(307, 352), (297, 295), (282, 352)], fill=tusk, outline=line, width=5)
# red circle with X, on top
red = (215, 25, 25, 255)
d.ellipse((24, 24, S - 24, S - 24), outline=red, width=40)
off = 105
d.line((off, off, S - off, S - off), fill=red, width=40)
d.line((S - off, off, off, S - off), fill=red, width=40)
img.save("art/icon-512.png")
small = img.resize((64, 64), Image.LANCZOS)
small.save("SupGuildBlacklist/Media/Icon.tga")
small.save("art/icon-64.png")
