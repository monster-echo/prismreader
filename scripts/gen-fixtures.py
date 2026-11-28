#!/usr/bin/env python3
"""生成阅读器的随包素材与开发测试素材。

随包（上架保留）：
  rawfile/books/prism_reader_guide.epub   原创《棱镜阅读使用指南》——唯一的内置示例书
开发自测（上架前删除 rawfile/devtest）：
  rawfile/devtest/sample.pdf              带书签大纲、大留白的英文 PDF（测渲染 / 大纲 / 切白边）
  rawfile/devtest/sample_utf8.txt         多章中文 TXT（测分章）
  rawfile/devtest/sample_gbk.txt          同一内容的 GB18030 编码（测编码识别）

用法：python3 scripts/gen-fixtures.py
"""
from __future__ import annotations

import os
import zipfile
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RAW = os.path.join(ROOT, "entry", "src", "main", "resources", "rawfile")
BOOKS = os.path.join(RAW, "books")
DEV = os.path.join(RAW, "devtest")

GUIDE_TITLE = "棱镜阅读使用指南"
GUIDE_AUTHOR = "棱镜阅读"


def _cover(path: str) -> None:
    S = 3
    w, h = 180 * S, 240 * S
    img = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(img)
    c0, c1, c2 = (0x1E, 0x3A, 0x8A), (0x25, 0x63, 0xEB), (0x7C, 0x3A, 0xED)
    for y in range(h):
        for x in range(w):
            t = (x / w + y / h) / 2
            c = c0 if t < 0.5 else None
            if c is None:
                k = (t - 0.5) / 0.5
                a = c1
                c = tuple(int(a[i] + (c2[i] - a[i]) * k) for i in range(3))
            else:
                k = t / 0.5
                c = tuple(int(c0[i] + (c1[i] - c0[i]) * k) for i in range(3))
            d.point((x, y), c)
    # 三棱折光
    d.polygon([(100 * S, 70 * S), (128 * S, 118 * S), (72 * S, 118 * S)], outline=(255, 255, 255), width=3 * S)
    d.line([(52 * S, 62 * S), (98 * S, 88 * S)], fill=(255, 255, 255), width=2 * S)
    for color, y in [((0xFF, 0xD8, 0x6A), 128), ((0xFF, 0x8F, 0xAB), 138), ((0x7D, 0xF0, 0xD4), 148)]:
        d.line([(104 * S, y * S), (146 * S, (y - 10) * S)], fill=color, width=3 * S)
    d.text((20 * S, 190 * S), "PRISM READER", fill=(255, 255, 255))
    img = img.resize((180, 240), Image.LANCZOS)
    img.save(path, "JPEG", quality=92)


def _page(title: str, body: str, prev_href: str, next_href: str) -> str:
    nav = []
    if prev_href:
        nav.append(f'<p class="pagenav"><a href="{prev_href}">上一章</a></p>')
    if next_href:
        nav.append(f'<p class="pagenav"><a href="{next_href}">下一章</a></p>')
    return f"""<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="zh-CN" xml:lang="zh-CN">
<head>
  <meta charset="utf-8"/>
  <title>{title}</title>
  <link rel="stylesheet" type="text/css" href="style.css"/>
</head>
<body>
<section epub:type="chapter">
  <h1>{title}</h1>
{body}
  {''.join(nav)}
</section>
</body>
</html>
"""


def write_guide_epub(path: str) -> None:
    cover_png = os.path.join(BOOKS, "_cover.jpg")
    _cover(cover_png)

    chapters = [
        ("欢迎使用棱镜阅读", "ch1.xhtml",
         """
  <p>棱镜阅读是一款<em>纯粹、专业</em>的本地电子书阅读器。它没有书城，没有推送，也没有开屏广告——<strong>书架上的每一本书，都是你自己放进去的</strong>。</p>
  <p>我们相信，阅读是一件应该由读者完全掌控的事：你的书库保存在本机，你的划线与批注随时可以导出为纯文本，不需要依赖任何云端账号。</p>
  <blockquote><p>好的工具应当退居幕后，让文字本身成为主角。</p></blockquote>
  <h2>它能做什么</h2>
  <ul>
    <li>流畅阅读 EPUB、TXT 与 PDF 三种格式；</li>
    <li>字号、行距、页边距、翻页方式、字体，全部随你调整；</li>
    <li>长按划线、写批注、加书签，读完整理进你自己的笔记库。</li>
  </ul>
  <p>这本小册子本身也是一本 EPUB。你现在看到的排版，就是棱镜阅读呈现每一本书的方式。</p>
  <p><img src="images/prism.png" alt="三棱镜折射示意"/></p>
"""),
        ("导入你的第一本书", "ch2.xhtml",
         """
  <p>在书架右上角点一下「＋」，可以从两种方式里选一种：</p>
  <ol>
    <li><strong>选择书籍文件</strong>：从文件管理器里一次选中一本或多本 EPUB / TXT / PDF。这些文件会被复制进应用沙盒，原文件保持不动。</li>
    <li><strong>授权本地书库文件夹</strong>：适合书都放在同一个目录里的读者。应用只建立索引，按需原地读取，不会重复占用一份空间。</li>
  </ol>
  <p>导入过程在后台进行：解析中的书会在卡片位置显示一个轻量的骨架进度，不会阻塞你继续阅读已导入的书。</p>
  <h2>文件夹书库说明</h2>
  <p>授权的文件夹访问权由系统保管，重启后依然有效。如果你在文件管理器里移动或删除了其中的书籍，书架上对应的书会提示「文件已失效」，重新授权文件夹即可恢复。</p>
"""),
        ("阅读与排版", "ch3.xhtml",
         """
  <p>轻点屏幕中央可以呼出或收起工具栏；左右两侧的空白区域分别对应上一页与下一页。</p>
  <h2>四套护眼主题</h2>
  <p>素白纸、暖羊皮、护眼淡绿、深空夜间。四套配色都经过对比度校准，文字与背景的对比度均在 10:1 以上，长时间阅读也不容易疲劳。</p>
  <h2>排版参数</h2>
  <p>字号、行距、段距、页边距可以在「排版」面板里实时调整。选好之后，这套参数会成为所有书的默认排版。</p>
  <p>在平板或鸿蒙电脑上，横屏时默认使用双页对开，像摊开一本纸书。</p>
"""),
        ("划线、批注与导出", "ch4.xhtml",
         """
  <p>在正文里<em>长按</em>一个词或一句话，选中后会弹出一排轻量的操作：四色荧光划线、写批注、复制、全文搜索。</p>
  <p>拖动选区两端的把手，可以把范围扩展到相邻的行。遇到已有的划线，轻点它就能修改批注、换颜色或删除。</p>
  <blockquote><p>划线是对作者的回应，批注是对自己的回应。</p></blockquote>
  <p>「笔记」标签页会把所有的划线与批注按书籍聚合。Pro 用户可以一键导出为标准 Markdown 文件，直接放进 Obsidian、Notion 或任何本地知识库。</p>
"""),
        ("文件夹书库与备份", "ch5.xhtml",
         """
  <p>阅读进度、书签、划线和批注都保存在本机。为了换机或重装时不丢失这些积累，建议定期在「我的 → 数据」里导出一份备份。</p>
  <p>备份是一个很小的 JSON 文件，只包含进度与笔记，不包含书籍本身，所以无论书库多大都能秒级完成。恢复时可以先预览记录数量，再选择合并或覆盖。</p>
"""),
        ("常见问题", "ch6.xhtml",
         """
  <h2>支持哪些格式</h2>
  <p>EPUB（含图文与基本样式）、TXT（自动分章，支持 UTF-8 与 GB18030 编码）、PDF（大纲跳转、夜间反色、自动切白边）。</p>
  <h2>为什么没有书城</h2>
  <p>棱镜阅读只做阅读器，不做内容生意。我们希望它安静、克制，像一张干净的纸。</p>
  <h2>遇到问题怎么办</h2>
  <p>可以在「我的 → 关于」里找到我们的联系方式。你的每一条反馈，都会被认真读完。</p>
"""),
    ]

    css = """body { font-family: serif; line-height: 1.8; margin: 0 5%; }
h1 { font-size: 1.6em; text-align: center; margin: 1.2em 0 0.8em; }
h2 { font-size: 1.25em; margin: 1.2em 0 0.6em; }
p { text-indent: 2em; margin: 0 0 0.6em; text-align: justify; }
blockquote { margin: 0.8em 1.5em; border-left: 2px solid #999; padding-left: 0.8em; color: #444; }
blockquote p { text-indent: 0; }
.pagenav { text-indent: 0; text-align: center; font-size: 0.85em; }
img { max-width: 100%; display: block; margin: 0.8em auto; }
"""
    container = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""
    spine_items = []
    manifest = []
    toc_entries = []
    for idx, (title, href, _body) in enumerate(chapters):
        manifest.append(
            f'    <item id="ch{idx + 1}" href="{href}" media-type="application/xhtml+xml"/>')
        spine_items.append(f'    <itemref idref="ch{idx + 1}"/>')
        toc_entries.append((idx, title, href))

    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="zh-CN">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">urn:uuid:7f3b2f10-5c2e-4f0e-9a61-prismreader01</dc:identifier>
    <dc:title>{GUIDE_TITLE}</dc:title>
    <dc:creator>{GUIDE_AUTHOR}</dc:creator>
    <dc:language>zh-CN</dc:language>
    <dc:description>棱镜阅读的官方使用指南：导入、排版、划线批注、备份与常见问题。</dc:description>
    <meta property="dcterms:modified">2026-11-28T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
    <item id="cover-img" href="images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
    <item id="prism-img" href="images/prism.png" media-type="image/png"/>
{chr(10).join(manifest)}
  </manifest>
  <spine toc="ncx">
{chr(10).join(spine_items)}
  </spine>
</package>
"""
    nav_points = []
    ncx_points = []
    for idx, title, href in toc_entries:
        nav_points.append(
            f'      <li><a href="{href}">{title}</a></li>')
        ncx_points.append(
            f'    <navPoint id="np{idx + 1}" playOrder="{idx + 1}">'
            f'<navLabel><text>{title}</text></navLabel><content src="{href}"/></navPoint>')
    nav = f"""<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="zh-CN">
<head><meta charset="utf-8"/><title>目录</title></head>
<body>
  <nav epub:type="toc" id="toc">
    <h1>目录</h1>
    <ol>
{chr(10).join(nav_points)}
    </ol>
  </nav>
</body>
</html>
"""
    ncx = f"""<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head>
    <meta name="dtb:uid" content="urn:uuid:7f3b2f10-5c2e-4f0e-9a61-prismreader01"/>
  </head>
  <docTitle><text>{GUIDE_TITLE}</text></docTitle>
  <navMap>
{chr(10).join(ncx_points)}
  </navMap>
</ncx>
"""
    prism_png = os.path.join(BOOKS, "_prism.png")
    img = Image.new("RGBA", (640, 320), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.polygon([(320, 40), (420, 240), (220, 240)], outline=(37, 99, 235, 255), width=6)
    d.line([(90, 60), (300, 150)], fill=(120, 130, 150, 255), width=5)
    for color, dx in [((255, 216, 106, 255), -50), ((255, 143, 171, 255), 0), ((125, 240, 212, 255), 50)]:
        d.line([(360, 160), (600, 170 + dx)], fill=color, width=7)
    img.save(prism_png)

    with zipfile.ZipFile(path, "w") as z:
        # mimetype 必须是第一个条目且不压缩
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", container, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/nav.xhtml", nav, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/toc.ncx", ncx, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/style.css", css, compress_type=zipfile.ZIP_DEFLATED)
        z.write(cover_png, "OEBPS/images/cover.jpg", compress_type=zipfile.ZIP_STORED)
        z.write(prism_png, "OEBPS/images/prism.png", compress_type=zipfile.ZIP_STORED)
        for title, href, _body in chapters:
            idx = [c[1] for c in chapters].index(href)
            prev_href = chapters[idx - 1][1] if idx > 0 else ""
            next_href = chapters[idx + 1][1] if idx + 1 < len(chapters) else ""
            z.writestr(f"OEBPS/{href}", _page(title, _body, prev_href, next_href),
                       compress_type=zipfile.ZIP_DEFLATED)
    for tmp in (cover_png, prism_png):
        os.remove(tmp)


def write_sample_pdf(path: str) -> None:
    """手写一份最小合法 PDF：6 页英文、中央内容区四周大留白、带两级书签大纲。"""
    chapters = [
        ("Chapter 1 Introduction", [
            "This sample document exists to exercise the Prism Reader PDF engine.",
            "The text sits in a narrow column with generous white margins, so that the",
            "automatic margin-cropping feature has something obvious to crop.",
        ]),
        ("Chapter 2 Rendering", [
            "Pages are rasterised off the main thread by PDF Kit and cached as bitmaps.",
            "Pinch to zoom, tap the centre to bring up the toolbar, and swipe to turn pages.",
        ]),
        ("Chapter 3 Outline", [
            "Each chapter here is also a bookmark in the document outline.",
            "The reader parses the outline so you can jump straight to a chapter.",
        ]),
    ]
    objects: dict[int, bytes] = {}

    def obj(num: int, body: bytes | str) -> None:
        objects[num] = body.encode("latin-1") if isinstance(body, str) else body

    pages: list[int] = []
    contents: list[int] = []
    outline_first = 100
    page_no = 0
    outline_ids: list[int] = []
    for ci, (title, lines) in enumerate(chapters):
        for sub in range(2):
            page_no += 1
            page_ref = 10 + page_no * 2
            content_ref = page_ref + 1
            pages.append(page_ref)
            contents.append(content_ref)
            parts = [f"BT /F1 20 Tf 180 700 Td ({title}) Tj ET"]
            if sub == 1:
                parts.append("BT /F2 12 Tf 180 676 Td (continued) Tj ET")
            y = 640
            for ln in lines:
                y -= 20
                parts.append(f"BT /F2 14 Tf 180 {y} Td ({ln}) Tj ET")
            for k in range(14):
                y -= 20
                parts.append(
                    f"BT /F2 14 Tf 180 {y} Td (Filler paragraph {k + 1}: the quick brown fox jumps"
                    f" over the lazy dog 0123456789.) Tj ET")
            stream = "\n".join(parts).encode("latin-1")
            obj(content_ref,
                f"<< /Length {len(stream)} >>\nstream\n".encode("latin-1") + stream + b"\nendstream")
            if sub == 0:
                outline_ids.append(page_ref)
    for i, pref in enumerate(pages):
        obj(pref,
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
            f"/Resources << /Font << /F1 10 0 R /F2 11 0 R >> >> /Contents {contents[i]} 0 R >>")
    obj(1, "<< /Type /Catalog /Pages 2 0 R /Outlines 50 0 R /PageMode /UseOutlines >>")
    obj(2, f"<< /Type /Pages /Kids [{' '.join(f'{p} 0 R' for p in pages)}] /Count {len(pages)} >>")
    obj(10, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    obj(11, "<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman >>")
    n = len(outline_ids)
    obj(50, f"<< /Type /Outlines /First {outline_first} 0 R /Last {outline_first + n - 1} 0 R /Count {n} >>")
    for k, pref in enumerate(outline_ids):
        nxt = f"/Next {outline_first + k + 1} 0 R" if k + 1 < n else ""
        prv = f"/Prev {outline_first + k - 1} 0 R" if k > 0 else ""
        title = chapters[k][0].replace("(", "\\(").replace(")", "\\)")
        obj(outline_first + k,
            f"<< /Title ({title}) /Parent 50 0 R {prv} {nxt} /Dest [{pref} 0 R /XYZ 0 842 0] >>")

    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets: dict[int, int] = {}
    for num in sorted(objects):
        offsets[num] = len(out)
        out += f"{num} 0 obj\n".encode("latin-1") + objects[num] + b"\nendobj\n"
    xref_at = len(out)
    maxnum = max(objects)
    out += f"xref\n0 {maxnum + 1}\n".encode("latin-1")
    out += b"0000000000 65535 f \n"
    for num in range(1, maxnum + 1):
        if num in offsets:
            out += f"{offsets[num]:010d} 00000 n \n".encode("latin-1")
        else:
            out += b"0000000000 65535 f \n"
    out += (f"trailer\n<< /Size {maxnum + 1} /Root 1 0 R >>\nstartxref\n{xref_at}\n%%EOF\n").encode("latin-1")
    with open(path, "wb") as f:
        f.write(bytes(out))


STORY_HEADS = [
    "第一章 山谷来信", "第二章 旧图书馆", "第三章 三棱镜", "第四章 夜航", "第五章 归途",
    "第六章 雨停之后", "第七章 海边的钟楼", "第八章 灯塔看守人",
]


def _story_text() -> str:
    out = []
    for hi, head in enumerate(STORY_HEADS):
        out.append(head)
        out.append("")
        for k in range(14):
            out.append(
                f"这是用于测试分章与分页的第{hi + 1}章第{k + 1}段。"
                "山谷里的风从北面吹来，带着松脂和潮湿泥土的气味，掠过一排排安静的屋顶。"
                "The quick brown fox jumps over the lazy dog. "
                "林舟把信折好放回口袋，抬头看了看天色，决定在天黑之前赶到镇上。"
                "“你还记得那座图书馆吗？”她忽然问，声音轻得像一页被翻动的纸。")
            out.append("")
    return "\n".join(out)


def main() -> None:
    os.makedirs(BOOKS, exist_ok=True)
    os.makedirs(DEV, exist_ok=True)
    write_guide_epub(os.path.join(BOOKS, "prism_reader_guide.epub"))
    write_sample_pdf(os.path.join(DEV, "sample.pdf"))
    story = _story_text()
    with open(os.path.join(DEV, "sample_utf8.txt"), "w", encoding="utf-8") as f:
        f.write("山谷来信\n作者：棱镜阅读测试\n\n" + story)
    with open(os.path.join(DEV, "sample_gbk.txt"), "wb") as f:
        f.write(("山谷来信（GBK）\n作者：棱镜阅读测试\n\n" + story).encode("gb18030"))
    print("fixtures written to", BOOKS, "and", DEV)


if __name__ == "__main__":
    main()
