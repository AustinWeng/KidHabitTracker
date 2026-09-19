#!/usr/bin/env python3
"""點點任務 App Store 行銷截圖合成（1.16 版，10 張 × 3 語 × 2 裝置）。

README
======

用途
----
把模擬器拍的原始截圖（raw）加上粉彩背景、兩行標題、裝置外框、陰影與「新功能」膠囊，
輸出成可直接上傳 App Store Connect 的 RGB PNG（無 alpha）。
版面參數是從 1.12 成品（AppStoreScreenshots/v1.12）用 PIL 逐像素量出來的，
1.12 當時的合成腳本已遺失，這支是反推重建的正本。

輸入
----
1. 文案 JSON（--copy，預設 AppStoreScreenshots/tools/copy_1.16.json）
   只讀 frames[]：{nn, slug, variant, badge, captions{locale: [line1, line2]}}
2. 原始截圖目錄（--raw），結構：
       <raw>/<locale>/<device>/<slug>[__<variant>].png
   locale ∈ zh-Hant / en-US / ja；device ∈ iphone69（1320x2868）/ ipad13（2064x2752）
   原始截圖必須是直式、且尺寸等於上面的原生解析度（腳本會檢查）。

輸出
----
  AppStoreScreenshots/v1.16/<locale>/<device>_NN.png     NN = 01..10
  iPhone 6.9"：1320x2868 RGB；iPad 13"：2064x2752 RGB
  加 --fastlane 時同時複製到 fastlane/screenshots/<locale>/<device>_NN.png
  加 --contact DIR 時每個語言 × 裝置輸出一張接觸表 DIR/contact_1.16_<locale>_<device>.png

如何重跑
--------
  python3 AppStoreScreenshots/tools/compose_1.16.py \
      --raw /path/to/scratchpad/mkt/raw --fastlane --contact /path/to/scratchpad/mkt
  只重跑部分：--locales ja --devices ipad13 --frames 02,06

字型
----
  zh-Hant：PingFang TC Semibold（macOS 系統字型；1.12 量測 IoU 0.81–0.90，
           ZenMaruGothic 缺「你歲每爸說」等繁中字，不能用）
  ja     ：ZenMaruGothic-Bold（App 內建，KidHabitTracker/Resources/Fonts）
  en-US  ：Fredoka-Bold（App 內建，1.12 量測 IoU 0.93–0.98）

量測自 1.12 成品的版面參數（像素，iPhone / iPad）
------------------------------------------------
  背景：6 色粉彩循環（第 7 張回到第 1 色），單色平塗
  標題：色 #3F2D56；字級 100 / 156；
        第一行 ascender 頂 = int(0.045 × 畫布高)（129 / 123）；PIL anchor='ma' 水平置中；
        第二行再往下 int(1.38 × 字級)（1.12 重算後標題像素差為 0）
        任一行寬 > 0.92 × 畫布寬 時，兩行一起以 4px 為一級縮小字級
  外框：底邊固定在 畫布高 − 0.0345 × 畫布高（外緣 y=2768 / 2656）；
        頂 = 標題頂 + 行數 × int(1.38 × 字級) + int(0.022 × 畫布高)（63 / 60）；寬由原始截圖長寬比推得、水平置中
        （標準兩行：外框 1059x2301 @ (131,468) / 1533x2044 @ (266,613)）
        截圖等比縮放到外框大小、以外框圓角裁切；描邊 #3F2D56，9 / 14 px 畫在截圖上
        圓角半徑 = 外框寬 × 0.0765 / 0.0757（81 / 116）
  瀏海膠囊（僅 iPhone）：黑色，寬 0.2833、高 0.0822、距外框頂 0.0321（皆 × 外框寬）
  陰影：黑色、alpha 0.20、位移 (+8, +14)、GaussianBlur 20（兩種裝置相同）
  新功能膠囊（1.16 新增，1.12 沒有）：畫在標題上方的頂部留白，App 主粉紅 #FF8FD2 底、
        #3F2D56 字，高 62 / 76 px（中心 y=88 / 82），不改動標題與外框位置
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import shutil
import sys

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
FONT_DIR = os.path.join(REPO, "KidHabitTracker", "Resources", "Fonts")

LOCALES = ["zh-Hant", "en-US", "ja"]
DEVICES = ["iphone69", "ipad13"]

INK = (63, 45, 86)  # #3F2D56 標題與外框描邊
BADGE_FILL = (255, 143, 210)  # #FF8FD2 App pinkPalette.primary
BADGE_TEXT = INK
BG_CYCLE = [  # 1.12 量到的 6 色，依序循環
    (255, 223, 236),  # 粉 #FFDFEC
    (220, 235, 251),  # 藍 #DCEBFB
    (255, 243, 220),  # 奶油 #FFF3DC
    (227, 244, 224),  # 綠 #E3F4E0
    (234, 221, 248),  # 薰衣草 #EADDF8
    (255, 232, 214),  # 蜜桃 #FFE8D6
]
BADGE_LABEL = {"zh-Hant": "新功能", "en-US": "NEW", "ja": "新機能"}

SPEC = {
    "iphone69": dict(
        W=1320,
        H=2868,
        font=100,
        title_top=0.045,
        max_text_w=0.92,
        gap=0.022,
        bottom_margin=0.0345,
        stroke=9,
        radius=0.0765,
        island=dict(w=0.2833, h=0.0822, top=0.0321),
        badge=dict(h=62, font=36, pad=30, center_y=88),
    ),
    "ipad13": dict(
        W=2064,
        H=2752,
        font=156,
        title_top=0.045,
        max_text_w=0.92,
        gap=0.022,
        bottom_margin=0.0345,
        stroke=14,
        radius=0.0757,
        island=None,
        badge=dict(h=76, font=44, pad=36, center_y=82),
    ),
}
LINE_PITCH = 1.38
SHRINK_STEP = 4
SHADOW = dict(dx=8, dy=14, blur=20, alpha=0.20)
SS = 4  # 遮罩超取樣倍率（圓角反鋸齒）


# ---------------------------------------------------------------- fonts
def _pingfang_tc_semibold() -> tuple[str, int]:
    cands = glob.glob(
        "/System/Library/AssetsV2/com_apple_MobileAsset_Font*/*/AssetData/PingFang.ttc"
    )
    cands += ["/System/Library/Fonts/PingFang.ttc", "/Library/Fonts/PingFang.ttc"]
    for path in cands:
        if not os.path.exists(path):
            continue
        for idx in range(40):
            try:
                fam, style = ImageFont.truetype(path, 20, index=idx).getname()
            except OSError:
                break
            if fam == "PingFang TC" and style == "Semibold":
                return path, idx
    sys.exit("找不到 PingFang TC Semibold（macOS 系統字型）。zh-Hant 標題需要它。")


def font_spec(locale: str) -> tuple[str, int]:
    if locale == "zh-Hant":
        return _pingfang_tc_semibold()
    if locale == "ja":
        return os.path.join(FONT_DIR, "ZenMaruGothic-Bold.ttf"), 0
    return os.path.join(FONT_DIR, "Fredoka-Bold.ttf"), 0


_font_cache: dict = {}


def get_font(locale: str, size: int) -> ImageFont.FreeTypeFont:
    key = (locale, size)
    if key not in _font_cache:
        path, idx = font_spec(locale)
        _font_cache[key] = ImageFont.truetype(path, size, index=idx)
    return _font_cache[key]


def check_glyphs(locale: str, text: str) -> None:
    from fontTools.ttLib import TTFont  # 只用來檢查缺字

    path, idx = font_spec(locale)
    tt = TTFont(path, fontNumber=idx) if path.endswith(".ttc") else TTFont(path)
    cmap = tt.getBestCmap()
    missing = sorted({ch for ch in text if ch.strip() and ord(ch) not in cmap})
    if missing:
        sys.exit(
            f"[{locale}] 字型 {os.path.basename(path)} 缺字：{''.join(missing)}（文字：{text}）"
        )


# ---------------------------------------------------------------- helpers
def rounded_mask(
    size: tuple[int, int], box: tuple[float, float, float, float], radius: float
) -> Image.Image:
    """反鋸齒圓角矩形遮罩（box 為浮點外緣座標，右下為開區間）。"""
    w, h = size
    big = Image.new("L", (w * SS, h * SS), 0)
    x0, y0, x1, y1 = box
    ImageDraw.Draw(big).rounded_rectangle(
        (x0 * SS, y0 * SS, x1 * SS - 1, y1 * SS - 1), radius=radius * SS, fill=255
    )
    return big.resize((w, h), Image.LANCZOS)


def title_size(spec: dict, locale: str, lines: list[str]) -> int:
    size = spec["font"]
    limit = spec["max_text_w"] * spec["W"]
    while size > 20 and max(get_font(locale, size).getlength(t) for t in lines) > limit:
        size -= SHRINK_STEP
    return size


def title_top(spec: dict) -> int:
    return int(spec["title_top"] * spec["H"])        # 129 / 123（與 1.12 逐像素一致）


def line_pitch(size: int) -> int:
    return int(size * LINE_PITCH)                    # 138 / 215（縮字時 110、115、132…）


def frame_box(spec: dict, n_lines: int, size: int, raw_w: int, raw_h: int):
    W, H = spec["W"], spec["H"]
    top = title_top(spec) + n_lines * line_pitch(size) + int(spec["gap"] * H)
    bottom = int(H - spec["bottom_margin"] * H)  # 外緣下界（開區間）
    fh = bottom - top
    fw = int(fh * raw_w / raw_h + 0.5)
    x = int((W - fw) / 2 + 0.5)
    return x, top, fw, fh


# ---------------------------------------------------------------- compose
def compose(
    raw_path: str, device: str, locale: str, lines: list[str], badge: bool, bg: tuple
) -> Image.Image:
    spec = SPEC[device]
    W, H = spec["W"], spec["H"]
    raw = Image.open(raw_path)
    if raw.size != (W, H):
        sys.exit(f"原始截圖尺寸不對：{raw_path} 是 {raw.size}，應為 {(W, H)}")
    raw = raw.convert("RGB")

    canvas = Image.new("RGB", (W, H), bg)
    size = title_size(spec, locale, lines)
    fx, fy, fw, fh = frame_box(spec, len(lines), size, W, H)
    radius = fw * spec["radius"]

    # 陰影
    sh = rounded_mask(
        (W, H),
        (
            fx + SHADOW["dx"],
            fy + SHADOW["dy"],
            fx + fw + SHADOW["dx"],
            fy + fh + SHADOW["dy"],
        ),
        radius,
    )
    sh = sh.filter(ImageFilter.GaussianBlur(SHADOW["blur"])).point(
        lambda v: round(v * SHADOW["alpha"])
    )
    canvas.paste(Image.new("RGB", (W, H), (0, 0, 0)), (0, 0), sh)

    # 截圖（等比縮到外框大小，以外框圓角裁切）
    shot = raw.resize((fw, fh), Image.LANCZOS)
    canvas.paste(shot, (fx, fy), rounded_mask((fw, fh), (0, 0, fw, fh), radius))

    # 描邊：外圓角 − 內圓角
    s = spec["stroke"]
    outer = rounded_mask((W, H), (fx, fy, fx + fw, fy + fh), radius)
    inner = rounded_mask(
        (W, H), (fx + s, fy + s, fx + fw - s, fy + fh - s), max(1, radius - s)
    )

    ring = ImageChops.subtract(outer, inner)
    canvas.paste(Image.new("RGB", (W, H), INK), (0, 0), ring)

    # 瀏海膠囊（iPhone）
    isl = spec["island"]
    if isl:
        iw, ih = fw * isl["w"], fw * isl["h"]
        ix = fx + (fw - iw) / 2
        iy = fy + fw * isl["top"]
        m = rounded_mask((W, H), (ix, iy, ix + iw, iy + ih), ih / 2)
        canvas.paste(Image.new("RGB", (W, H), (0, 0, 0)), (0, 0), m)

    # 標題
    d = ImageDraw.Draw(canvas)
    font = get_font(locale, size)
    top = title_top(spec)
    for i, t in enumerate(lines):
        d.text(
            (W / 2, top + i * line_pitch(size)), t, font=font, fill=INK, anchor="ma"
        )

    # 新功能膠囊
    if badge:
        b = spec["badge"]
        label = BADGE_LABEL[locale]
        bf = get_font(locale, b["font"])
        l, t0, r, b0 = bf.getbbox(label, anchor="ls")
        tw = bf.getlength(label)
        bw, bh = tw + 2 * b["pad"], b["h"]
        bx, by = (W - bw) / 2, b["center_y"] - bh / 2
        canvas.paste(
            Image.new("RGB", (W, H), BADGE_FILL),
            (0, 0),
            rounded_mask((W, H), (bx, by, bx + bw, by + bh), bh / 2),
        )
        baseline = b["center_y"] - (t0 + b0) / 2  # 墨跡垂直置中
        d.text((W / 2, baseline), label, font=bf, fill=BADGE_TEXT, anchor="ms")

    return canvas


def contact_sheet(paths: list[str], out: str, device: str) -> None:
    per_row = 5
    th = 1100 if device == "iphone69" else 900
    ims = [Image.open(p) for p in paths]
    tw = round(ims[0].width * th / ims[0].height)
    gap = 16
    rows = (len(ims) + per_row - 1) // per_row
    sheet = Image.new(
        "RGB",
        (per_row * tw + (per_row + 1) * gap, rows * th + (rows + 1) * gap),
        (120, 120, 120),
    )
    for i, im in enumerate(ims):
        r, c = divmod(i, per_row)
        sheet.paste(
            im.resize((tw, th), Image.LANCZOS),
            (gap + c * (tw + gap), gap + r * (th + gap)),
        )
    sheet.save(out)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument(
        "--copy", default=os.path.join(os.path.dirname(__file__), "copy_1.16.json")
    )
    ap.add_argument(
        "--raw",
        required=True,
        help="原始截圖根目錄：<raw>/<locale>/<device>/<slug>[__variant].png",
    )
    ap.add_argument("--out", default=os.path.join(REPO, "AppStoreScreenshots", "v1.16"))
    ap.add_argument(
        "--fastlane",
        action="store_true",
        help="同時複製到 fastlane/screenshots/<locale>/",
    )
    ap.add_argument("--contact", help="接觸表輸出目錄")
    ap.add_argument("--locales", default=",".join(LOCALES))
    ap.add_argument("--devices", default=",".join(DEVICES))
    ap.add_argument("--frames", help="只輸出指定 NN，例如 02,06")
    a = ap.parse_args()

    frames = json.load(open(a.copy, encoding="utf-8"))["frames"]
    only = set(a.frames.split(",")) if a.frames else None
    written = 0
    for locale in a.locales.split(","):
        for device in a.devices.split(","):
            outs = []
            for i, fr in enumerate(frames):
                nn = fr["nn"]
                name = fr["slug"] + (f"__{fr['variant']}" if fr.get("variant") else "")
                raw_path = os.path.join(a.raw, locale, device, name + ".png")
                out_path = os.path.join(a.out, locale, f"{device}_{nn}.png")
                outs.append(out_path)
                if only and nn not in only:
                    continue
                if not os.path.exists(raw_path):
                    sys.exit(f"缺原始截圖：{raw_path}")
                lines = fr["captions"][locale]
                check_glyphs(
                    locale,
                    "".join(lines) + (BADGE_LABEL[locale] if fr.get("badge") else ""),
                )
                img = compose(
                    raw_path,
                    device,
                    locale,
                    lines,
                    bool(fr.get("badge")),
                    BG_CYCLE[i % len(BG_CYCLE)],
                )
                os.makedirs(os.path.dirname(out_path), exist_ok=True)
                img.save(out_path, optimize=True)
                written += 1
                if a.fastlane:
                    fl = os.path.join(
                        REPO, "fastlane", "screenshots", locale, f"{device}_{nn}.png"
                    )
                    os.makedirs(os.path.dirname(fl), exist_ok=True)
                    shutil.copyfile(out_path, fl)
                print(
                    f"{locale:8s} {device:9s} {nn} {name:28s} size={title_size(SPEC[device], locale, lines)}"
                )
            if a.contact and all(os.path.exists(p) for p in outs):
                os.makedirs(a.contact, exist_ok=True)
                contact_sheet(
                    outs,
                    os.path.join(a.contact, f"contact_1.16_{locale}_{device}.png"),
                    device,
                )
    print(f"寫出 {written} 張")


if __name__ == "__main__":
    main()
