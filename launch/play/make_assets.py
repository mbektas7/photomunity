"""Play Store görselleri: launch/screenshots/{tr,en} içindeki App Store tanıtım görsellerinden üretilir.
iPhone çerçevesi ve durum çubuğu çıkarılır, 1080x1920 (9:16) yapılır. Çalıştırma: python launch/play/make_assets.py (Pillow gerekir)"""
import glob, os
from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps
R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
P = f'{R}/launch/play'
W, H = 1080, 1920
K = W / 1320

def rounded(im, r):
    m = Image.new('L', (im.width * 2, im.height * 2), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, m.width - 1, m.height - 1), r * 2, fill=255)
    return m.resize(im.size, Image.LANCZOS)

for lang in ('tr', 'en'):
    out = f'{P}/screenshots/{lang}'; os.makedirs(out, exist_ok=True)
    for f in sorted(glob.glob(f'{R}/launch/screenshots/{lang}/*.png')):
        src = Image.open(f).convert('RGB')
        top = next(y for y in range(450, 800) if all(max(src.getpixel((660, y + d))) < 30 for d in range(8)))
        body = src.crop((160, top + 28 + 140, 1160, 2790))          # durum çubuğunun altı
        base = src.resize((W, round(src.height * K)), Image.LANCZOS)
        off = round(top * K) - 370
        im = base.crop((0, off, W, off + H)).convert('RGB')
        pw = 900; b = 12
        body = body.resize((pw - 2 * b, round(body.height * (pw - 2 * b) / body.width)), Image.LANCZOS)
        panel = Image.new('RGB', (pw, body.height + b + 200), (12, 12, 16))
        panel.paste(body, (b, b), rounded(body, 44))
        x, y = (W - pw) // 2, 366
        sh = Image.new('L', (W, H), 0)
        ImageDraw.Draw(sh).rounded_rectangle((x, y + 10, x + pw, H + 200), 56, fill=110)
        im.paste((5, 5, 20), (0, 0), sh.filter(ImageFilter.GaussianBlur(28)))
        im.paste(panel, (x, y), rounded(panel, 56))
        im.save(f'{out}/{os.path.basename(f)}', optimize=True)

icon = Image.open(f'{R}/photomunity-mobile/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png').convert('L')
icon.resize((512, 512), Image.LANCZOS).convert('RGBA').save(f'{P}/icon-512.png', optimize=True)
mark = ImageOps.invert(icon).crop((190, 185, 835, 840))
TXT = {'tr': 'Fotoğrafçılar için topluluk', 'en': 'A community for photographers'}
for lang, t in TXT.items():
    bg = Image.new('RGB', (1024, 500))
    for y in range(500):
        k = y / 499
        ImageDraw.Draw(bg).line((0, y, 1024, y), fill=tuple(round(a + (c - a) * k) for a, c in zip((74, 112, 255), (24, 40, 150))))
    big = mark.resize((620, 620), Image.LANCZOS).point(lambda v: v * 22 // 255)
    bg.paste((255, 255, 255), (610, -60), big)
    m = mark.resize((112, 112), Image.LANCZOS); bg.paste((255, 255, 255), (72, 150), m)
    d = ImageDraw.Draw(bg)
    font = ImageFont.truetype(f'{R}/photomunity-mobile/assets/fonts/BricolageGrotesque-Variable.ttf', 84); font.set_variation_by_axes([96 if a['name'] == b'Optical Size' else 100 if a['name'] == b'Width' else 700 for a in font.get_variation_axes()])
    d.text((206, 206), 'Photomunity', font=font, fill='white', anchor='lm')
    f2 = ImageFont.truetype(f'{R}/photomunity-mobile/assets/fonts/BricolageGrotesque-Variable.ttf', 42); f2.set_variation_by_axes([42 if a['name'] == b'Optical Size' else 100 if a['name'] == b'Width' else 500 for a in f2.get_variation_axes()])
    d.text((74, 326), t, font=f2, fill=(225, 231, 255), anchor='lm')
    bg.save(f'{P}/feature-graphic-{lang}.png', optimize=True)
