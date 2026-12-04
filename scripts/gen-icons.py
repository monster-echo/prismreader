#!/usr/bin/env python3
"""生成棱镜阅读器的应用图标（分层图标 + 启动图标 + 应用内品牌标）。

唯一素材是 `design/app-icon-appgallery.png`——与 AppGallery 上架资料同一张图。
应用安装后的任务栏 / 桌面图标必须与商店图标一致，所以这里不再单独绘制书本。

  foreground.png  1024×1024 商店图标放大后的清晰版本
  background.png  1024×1024 同图大半径模糊，作为前景缩放时的环境底
  startIcon.png   256×256   启动窗口图标（圆角方）
  ic_brand_reader.png  192×192  应用内品牌标（侧栏 / 加载 / 关于）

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
SOURCE = os.path.join(ROOT, "design", "app-icon-appgallery.png")

SIZE = 1024
FG_SAFE = 900  # 分层图标前景安全区：商店图标是方形满幅，桌面图标会被系统裁切
RADIUS_RATIO = 13 / 44  # 与棱镜系列圆角一致


def rounded(im: Image.Image, size: int) -> Image.Image:
    out = im.resize((size, size), Image.LANCZOS).convert("RGBA")
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, size - 1, size - 1), radius=int(size * RADIUS_RATIO), fill=255)
    out.putalpha(mask)
    return out


def main() -> None:
    if not os.path.exists(SOURCE):
        raise SystemExit(f"缺少商店图标源文件: {SOURCE}")
    os.makedirs(APP_MEDIA, exist_ok=True)
    os.makedirs(ENTRY_MEDIA, exist_ok=True)

    src = Image.open(SOURCE).convert("RGB")
    icon = src.resize((SIZE, SIZE), Image.LANCZOS)
    icon = icon.filter(ImageFilter.UnsharpMask(radius=2, percent=70, threshold=2))
    # 前景本身不透明，背景只在系统缩放前景时露出；用图标边缘色即可，避免多存一张大图
    background = Image.new("RGB", (SIZE, SIZE), src.getpixel((0, 0)))

    # 商店图标是方形满幅；桌面 / 任务栏图标会被系统按圆形或圆角方形裁切，
    # 把整张图缩到 720 再居中，书本四周留出安全边，避免左右页角被裁掉。
    foreground = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    safe = icon.resize((FG_SAFE, FG_SAFE), Image.LANCZOS).convert("RGBA")
    foreground.alpha_composite(safe, ((SIZE - FG_SAFE) // 2, (SIZE - FG_SAFE) // 2))

    for name, im in (("foreground.png", foreground), ("background.png", background)):
        im.save(os.path.join(APP_MEDIA, name))
        im.save(os.path.join(ENTRY_MEDIA, name))

    composed = background.convert("RGBA")
    composed.alpha_composite(foreground)
    rounded(composed, 256).save(os.path.join(ENTRY_MEDIA, "startIcon.png"))
    rounded(composed, 192).save(os.path.join(ENTRY_MEDIA, "ic_brand_reader.png"))

    print("icons written to", APP_MEDIA, "and", ENTRY_MEDIA)


if __name__ == "__main__":
    main()
