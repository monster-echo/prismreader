#!/usr/bin/env python3
"""生成繁简转换字表（OpenCC 数据，Apache-2.0）。

产物：
  entry/src/main/resources/rawfile/dict/variant-t2s.json  繁 → 简
  entry/src/main/resources/rawfile/dict/variant-s2t.json  简 → 繁

结构：{"chars": {字: 字}, "phrases": {词: 词}}
- 只收录「等长」的映射：阅读器用扁平偏移记书签 / 划线，转换必须逐字符等长，否则位置会漂。
- 短语只收「和逐字转换结果不同」的条目，其余交给字表，控制体积。

用法：
  python3 scripts/gen-variant-dict.py            # 缺数据时自动下载
  python3 scripts/gen-variant-dict.py --offline  # 只用 .cache 里的数据
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(ROOT, "scripts", ".cache", "opencc")
OUT = os.path.join(ROOT, "entry", "src", "main", "resources", "rawfile", "dict")
BASE = "https://raw.githubusercontent.com/BYVoid/OpenCC/master/data/dictionary/"

FILES = ["TSCharacters.txt", "STCharacters.txt", "TSPhrases.txt", "STPhrases.txt"]


def fetch(name: str, offline: bool) -> str:
    path = os.path.join(CACHE, name)
    if os.path.exists(path):
        return path
    if offline:
        sys.exit(f"缺少缓存 {path}，去掉 --offline 先下载")
    os.makedirs(CACHE, exist_ok=True)
    print(f"下载 {name} …")
    urllib.request.urlretrieve(BASE + name, path)
    return path


def load(path: str) -> dict[str, str]:
    table: dict[str, str] = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            key = parts[0]
            values = parts[1].split()
            if key and values:
                table[key] = values[0]
    return table


def char_convert(text: str, chars: dict[str, str]) -> str:
    return "".join(chars.get(ch, ch) for ch in text)


def build(chars: dict[str, str], phrases: dict[str, str]) -> dict[str, dict[str, str]]:
    kept: dict[str, str] = {}
    for key, value in phrases.items():
        if len(key) != len(value) or len(key) < 2:
            continue
        if char_convert(key, chars) != value:
            kept[key] = value
    return {"chars": chars, "phrases": kept}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--offline", action="store_true")
    args = ap.parse_args()

    paths = {name: fetch(name, args.offline) for name in FILES}
    t2s = build(load(paths["TSCharacters.txt"]), load(paths["TSPhrases.txt"]))
    s2t = build(load(paths["STCharacters.txt"]), load(paths["STPhrases.txt"]))

    os.makedirs(OUT, exist_ok=True)
    for name, data in (("variant-t2s.json", t2s), ("variant-s2t.json", s2t)):
        path = os.path.join(OUT, name)
        with open(path, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
        size = os.path.getsize(path)
        print(f"{name}: 字 {len(data['chars'])}, 词 {len(data['phrases'])}, {size/1024:.1f} KB")


if __name__ == "__main__":
    main()
