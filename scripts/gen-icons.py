#!/usr/bin/env python3
"""生成棱镜阅读的应用图标（分层图标 + 启动图标 + 应用内品牌标）。

棱镜系列规范：系列符号 = 三棱折光角标，产品符号 = 书本。
  background.png  1024×1024 全幅品牌渐变（与棱镜播放器同源：蓝 → 青 → 紫）
  foreground.png  1024×1024 透明底，内容收在圆形 mask 安全区内（约 680px 见方）
  startIcon.png   256×256   启动窗口图标（渐变 + 前景合成）
  ic_brand_reader.png  应用内品牌标（渐变圆角方 + 书本），供设置页 / 关于页使用

注意：module.json5 的 $media:layered_image 解析到 entry 模块自己的 media 目录，
所以 AppScope 与 entry 两处的 background / foreground 都要写一份。

用法：python3 scripts/gen-icons.py   （依赖 Pillow）
"""
from __future__ import annotations

import os
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP_MEDIA = os.path.join(ROOT, "AppScope", "resources", "base", "media")
ENTRY_MEDIA = os.path.join(ROOT, "entry", "src", "main", "resources", "base", "media")

S = 4  # 超采样倍数
SIZE = 1024
W = SIZE * S

# 品牌渐变（与 ic_brand_prism.svg 的 p1 一致）
C0 = (0x5E, 0x8B, 0xFF)
C1 = (0x38, 0xBD, 0xF8)
C2 = (0x8B, 0x5C, 0xF6)


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def gradient(size: int, angle_deg: float = 45.0) -> Image.Image:
    """沿 angle 方向的蓝 → 青 → 紫三段线性渐变。"""
    img = Image.new("RGB", (size, size))
    px = img.load()
    import math
    rad = math.radians(angle_deg)
    dx, dy = math.cos(rad), math.sin(rad)
    # 投影范围
    lo = min(0, size * dx) + min(0, size * dy)
    hi = max(size * dx, 0) + max(size * dy, 0)
    span = hi - lo
    # 预先算好每一行 / 列的投影，再逐像素插值（size=4096 时约 1~2 秒）
    xs = [x * dx for x in range(size)]
    ys = [y * dy for y in range(size)]
    for y in range(size):
        base = ys[y] - lo
        row = [min(max((base + x) / span, 0.0), 1.0) for x in xs]
        for x in range(size):
            t = row[x]
            if t < 0.55:
                c = lerp(C0, C1, t / 0.55)
            else:
                c = lerp(C1, C2, (t - 0.55) / 0.45)
            px[x, y] = c
    return img


def rounded_mask(size: int, radius_ratio: float) -> Image.Image:
    m = Image.new("L", (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle(
        (0, 0, size - 1, size - 1), radius=int(size * radius_ratio), fill=255)
    return m


def book_foreground() -> Image.Image:
    """透明底书本 + 三棱折光角标。坐标均按 1024 画布给出，内部乘 S。"""
    img = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    def p(x, y):
        return (x * S, y * S)

    # 书本投影（柔和）
    shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    sd.polygon([p(512, 372), p(262, 318), p(262, 700), p(512, 752)], fill=(6, 12, 40, 110))
    sd.polygon([p(512, 372), p(762, 318), p(762, 700), p(512, 752)], fill=(6, 12, 40, 110))
    shadow = shadow.filter(ImageFilter.GaussianBlur(14 * S))
    shadow = shadow.transform((W, W), Image.AFFINE, (1, 0, 0, 0, 1, 26 * S))
    img.alpha_composite(shadow)

    # 左页（白）与右页（极淡冷灰，做出翻开的层次）
    d.polygon([p(512, 372), p(262, 318), p(262, 700), p(512, 752)], fill=(255, 255, 255, 255))
    d.polygon([p(512, 372), p(762, 318), p(762, 700), p(512, 752)], fill=(240, 245, 255, 255))

    # 书脊阴影
    d.polygon([p(498, 374), p(512, 372), p(512, 752), p(498, 749)], fill=(222, 230, 246, 255))
    d.polygon([p(512, 372), p(526, 374), p(526, 749), p(512, 752)], fill=(214, 223, 242, 255))

    # 左页正文线（跟随页面倾斜）
    line = (205, 219, 244, 255)
    for i, (y0, y1) in enumerate([(410, 424), (466, 480), (522, 536)]):
        xa, xb = 300, 472
        if i == 2:
            xb = 420
        d.polygon([p(xa, y0), p(xb, y0 + 10), p(xb, y1 + 10), p(xa, y1)], fill=line)

    # 右页：折射光谱带落在页面上（系列符号「三棱折光」的产品化表达）
    bands = [
        ((0xFF, 0xD8, 0x6A), 402),
        ((0xFF, 0x8F, 0xAB), 458),
        ((0x7D, 0xF0, 0xD4), 514),
        ((0x9F, 0xC4, 0xFF), 570),
    ]
    for color, y in bands:
        # 右页倾斜：x 越靠右 y 越高，线性 y = y + (x-512) * (-0.074)
        xa, xb = 552, 724
        ya, yb = y + (xa - 512) * -0.074, y + (xb - 512) * -0.074
        d.polygon([p(xa, ya), p(xb, yb), p(xb, yb + 15), p(xa, ya + 15)], fill=color + (255,))

    # 三棱镜（右页上方的小三角，白描边半透明面）
    tri = [p(612, 232), p(676, 344), p(548, 344)]
    d.polygon(tri, fill=(255, 255, 255, 70))
    d.polygon(tri, outline=(255, 255, 255, 255), width=9 * S)
    # 入射光束
    d.line([p(470, 196), p(600, 268)], fill=(255, 255, 255, 235), width=8 * S)

    return img.resize((SIZE, SIZE), Image.LANCZOS)


def main() -> None:
    os.makedirs(APP_MEDIA, exist_ok=True)
    os.makedirs(ENTRY_MEDIA, exist_ok=True)

    # 渐变是低频信号：先在小画布上逐像素算，再双三次放大到 1024，肉眼无差别且快两个数量级
    background = gradient(256).resize((SIZE, SIZE), Image.BICUBIC)
    foreground = book_foreground()

    layered = {
        "background.png": background,
        "foreground.png": foreground,
    }
    for name, im in layered.items():
        im.save(os.path.join(APP_MEDIA, name))
        im.save(os.path.join(ENTRY_MEDIA, name))

    # 启动图标：渐变圆角方 + 前景合成（前景整体下移一点，视觉居中）
    start = background.copy().convert("RGBA")
    fg = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    fg.alpha_composite(foreground, (0, -40))
    start.alpha_composite(fg)
    start = start.resize((256, 256), Image.LANCZOS)
    start.putalpha(rounded_mask(256, 13 / 44))
    start.save(os.path.join(ENTRY_MEDIA, "startIcon.png"))

    # 应用内品牌标：圆角方（rx = 13/44，与播放器 ic_brand_prism.svg 一致）
    brand = background.copy().convert("RGBA")
    brand.alpha_composite(fg)
    brand.putalpha(rounded_mask(SIZE, 13 / 44))
    brand.resize((192, 192), Image.LANCZOS).save(os.path.join(ENTRY_MEDIA, "ic_brand_reader.png"))

    print("icons written to", APP_MEDIA, "and", ENTRY_MEDIA)


if __name__ == "__main__":
    main()
