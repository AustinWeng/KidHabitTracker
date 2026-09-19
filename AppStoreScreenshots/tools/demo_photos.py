#!/usr/bin/env python3
"""點點任務行銷截圖用的示範旅行照片（程式生成的風景畫面，無人物、無版權素材）。

為什麼有這支
------------
1.15／1.16 的示範資料原本用粉色漸層色塊當旅行照片，行銷截圖 02／03 看起來像空殼。
這裡用 numpy／OpenCV 程式生成 11 張「像照片」的風景（水族館、海景、懸崖、街景夜色、
雷門燈籠、櫻花、荷花池、跨海步橋、日出、稻田、夕陽港口），不含任何人物或可辨識臉孔，
也不用任何第三方圖庫，沒有授權問題。

用法
----
  python3 AppStoreScreenshots/tools/demo_photos.py            # 輸出到 tools/demo_photos/
  python3 AppStoreScreenshots/tools/demo_photos.py --sheet X.png   # 另存一張總覽

輸出檔名 01.jpg..11.jpg 依 DataSeeder.seedDemoTrips 的插入順序（旅行 → 地點 → 照片）：
  01 02 美麗海水族館（水槽裡的鯨鯊、水族館外的海與伊江島）
  03    萬座毛（海崖）
  04    那霸國際通（黃昏街燈散景）
  05 06 淺草寺（紅燈籠、櫻花）
  07    上野（不忍池荷葉）
  08 09 三仙台（跨海步橋、日出）
  10    池上伯朗大道（稻田與筆直小路）
  11    台南安平（夕陽港口）

App 端（DEBUG、-screenshotMode）以 `-screenshotDemoPhotoDir=<目錄絕對路徑>` 讀取；
找不到檔案就退回原本的漸層圖。隨機種子固定，每次輸出相同。
repo 的 .gitignore 忽略 *.jpg，所以輸出檔不入版控：拍攝前先跑一次本腳本，
再把 01..11.jpg 複製到本機暫存目錄（例如 session scratchpad）傳給 App——
模擬器裡的 App 讀 Google Drive（~/Library/CloudStorage）路徑可能被 TCC 擋。

其他截圖鉤子（1.16 QA 後重拍時一起用，都只在 DEBUG＋-screenshotMode 生效）：
  -screenshotTravelFocus=3      旅行地圖初始鏡頭對準第 3 趟（沖繩），照片貼紙分開顯示
  -screenshotHideDestructive    地點卡不顯示紅色「刪除這個地點」
  -screenshotGrowth=chart       成長紀錄頁捲到曲線卡置頂（WHO 百分位下方那句同齡比較文字不入鏡）
"""

from __future__ import annotations

import argparse
import os

import cv2
import numpy as np
from PIL import Image

W, H = 1440, 1080
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "demo_photos")


# ---------------------------------------------------------------- helpers
def c(hexstr: str) -> np.ndarray:
    hexstr = hexstr.lstrip("#")
    return np.array([int(hexstr[i : i + 2], 16) / 255 for i in (0, 2, 4)], np.float32)


def noise(h: int, w: int, sx: float, sy: float, seed: int) -> np.ndarray:
    """平滑 value noise：特徵大小約 sx × sy 像素，值域 0..1。"""
    r = np.random.default_rng(seed)
    gw, gh = max(3, int(w / sx) + 3), max(3, int(h / sy) + 3)
    g = r.random((gh, gw)).astype(np.float32)
    return cv2.resize(g, (w, h), interpolation=cv2.INTER_CUBIC).clip(0, 1)


def fbm(h, w, sx, sy, seed, octaves=5, gain=0.5):
    total = np.zeros((h, w), np.float32)
    amp, norm = 1.0, 0.0
    for i in range(octaves):
        total += amp * noise(h, w, max(sx / 2**i, 2), max(sy / 2**i, 2), seed + i * 101)
        norm += amp
        amp *= gain
    return total / norm


def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def vgrad(colors: list[tuple[float, np.ndarray]], h=H, w=W) -> np.ndarray:
    """垂直漸層：colors = [(y 比例, rgb), ...]。"""
    ys = np.linspace(0, 1, h, dtype=np.float32)
    img = np.zeros((h, 3), np.float32)
    for ch in range(3):
        img[:, ch] = np.interp(
            ys, [p for p, _ in colors], [col[ch] for _, col in colors]
        )
    return np.repeat(img[:, None, :], w, axis=1)


def blend(base, color, mask):
    m = mask[..., None] if mask.ndim == 2 else mask
    return base * (1 - m) + np.asarray(color, np.float32) * m


def poly_mask(points, h=H, w=W, blur=1.5):
    m = np.zeros((h * 2, w * 2), np.uint8)
    pts = (np.asarray(points, np.float32) * 2).astype(np.int32)
    cv2.fillPoly(m, [pts], 255, lineType=cv2.LINE_AA)
    m = cv2.resize(m, (w, h), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
    if blur:
        m = cv2.GaussianBlur(m, (0, 0), blur)
    return m


def ellipse_mask(cx, cy, rx, ry, angle=0, h=H, w=W, blur=1.0):
    m = np.zeros((h, w), np.uint8)
    cv2.ellipse(
        m,
        (int(cx), int(cy)),
        (max(1, int(rx)), max(1, int(ry))),
        angle,
        0,
        360,
        255,
        -1,
        cv2.LINE_AA,
    )
    m = m.astype(np.float32) / 255
    if blur:
        m = cv2.GaussianBlur(m, (0, 0), blur)
    return m


def clouds(seed, horizon, top=0.0, cover=0.55, soft=0.18, squash=3.0):
    """積雲：fbm 門檻＋底部陰影。回傳 (mask, shade)。"""
    n = fbm(H, W, 420, 420 / squash, seed, octaves=6)
    ys = np.linspace(0, 1, H, dtype=np.float32)[:, None]
    band = smooth(top, top + 0.12, ys) * (1 - smooth(horizon - 0.06, horizon, ys))
    m = smooth(cover, cover + soft, n) * band
    shade = np.clip((n - cover) * 2.2, 0, 1)
    return m, shade


def sky_with_clouds(img, seed, horizon, cover=0.56, top=0.0, tint=c("#ffffff")):
    m, shade = clouds(seed, horizon, top=top, cover=cover)
    base_c = tint * 0.98
    under = c("#b9c4d6")
    col = (
        under[None, None, :] * (1 - shade[..., None])
        + base_c[None, None, :] * shade[..., None]
    )
    return img * (1 - m[..., None]) + col * m[..., None]


def sea(img, horizon, far, near, seed, glint=0.25, wave=1.0):
    ys = np.linspace(0, 1, H, dtype=np.float32)
    t = np.clip((ys - horizon) / (1 - horizon), 0, 1)[:, None]
    grad = far[None, None, :] * (1 - t[..., None]) + near[None, None, :] * t[..., None]
    grad = np.repeat(grad, W, axis=1) if grad.shape[1] == 1 else grad
    # 近大遠小的波紋：用垂直壓扁的雜訊，越近越粗
    w1 = fbm(H, W, 90, 7, seed, octaves=4)
    w2 = fbm(H, W, 260, 22, seed + 7, octaves=4)
    tt = t
    waves = w1 * (1 - tt) + w2 * tt
    shade = (waves - 0.5) * 0.28 * wave
    out = grad * (1 + shade[..., None])
    spark = (
        smooth(0.70, 0.80, fbm(H, W, 30, 4, seed + 13, octaves=3))
        * glint
        * (1 - tt * 0.6)
    )
    out = out + spark[..., None] * 0.6
    mask = (ys >= horizon).astype(np.float32)[:, None]
    mask = cv2.GaussianBlur(np.repeat(mask, W, axis=1), (0, 0), 1.2)
    return img * (1 - mask[..., None]) + out * mask[..., None]


def finish(img, seed, vignette=0.28, grain=0.018, bloom=0.0, warm=0.0):
    img = np.clip(img, 0, 1.5)
    if bloom:
        bright = np.clip(img - 0.75, 0, 1)
        img = img + cv2.GaussianBlur(bright, (0, 0), 25) * bloom
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    d = np.sqrt(((xx - W / 2) / (W / 2)) ** 2 + ((yy - H / 2) / (H / 2)) ** 2)
    img = img * (1 - vignette * np.clip(d - 0.55, 0, 1)[..., None] ** 1.4)
    if warm:
        img = img * np.array([1 + warm, 1, 1 - warm], np.float32)
    r = np.random.default_rng(seed + 999)
    img = img + r.normal(0, grain, (H, W, 1)).astype(np.float32)
    # 輕微鏡頭柔化，去掉程式圖的銳利邊
    img = cv2.GaussianBlur(img, (0, 0), 0.7)
    return np.clip(img, 0, 1)


def ridge(seed, base, amp, scale, x0=0, x1=W):
    """1D fbm 山稜線（回傳每個 x 的 y）。"""
    n = fbm(1, W, scale, 1, seed, octaves=6)[0]
    return base - amp * n


def fill_below(img, ys_line, color, feather=1.2, tex=None):
    yy = np.arange(H, dtype=np.float32)[:, None]
    m = np.clip((yy - ys_line[None, :]) / feather + 0.5, 0, 1)
    col = np.asarray(color, np.float32)[None, None, :] * np.ones((H, W, 1), np.float32)
    if tex is not None:
        col = col * tex[..., None]
    return img * (1 - m[..., None]) + col * m[..., None], m


# ---------------------------------------------------------------- scenes
def aquarium_whale_shark(seed=1):
    img = vgrad([(0, c("#3d9cc4")), (0.45, c("#15628f")), (1, c("#062a4a"))])
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    # 由上往下的光束
    n1 = fbm(1, W * 2, 26, 1, seed, octaves=4)[0]
    xs = np.clip((xx + yy * 0.32).astype(np.int32), 0, W * 2 - 1)
    rays = smooth(0.52, 0.8, n1[xs]) * (1 - yy / H) ** 1.8 * 0.33
    img = img + rays[..., None] * c("#bfe8ff")
    haze = fbm(H, W, 500, 400, seed + 3) - 0.5
    img = img * (1 + haze[..., None] * 0.25)

    # 遠處魚群
    r = np.random.default_rng(seed)
    fish = np.zeros((H, W), np.float32)
    for _ in range(70):
        cx, cy = r.uniform(0, W), r.uniform(H * 0.1, H * 0.55)
        s = r.uniform(5, 13)
        fish = np.maximum(
            fish, ellipse_mask(cx, cy, s * 2.2, s * 0.8, r.uniform(-12, 12), blur=1.4)
        )
    img = blend(img, c("#0b3552"), fish * 0.55)

    # 鯨鯊（側面、略往右上游）：鈍頭流線身形＋新月形尾鰭
    cx, cy, L = W * 0.46, H * 0.52, W * 0.62
    t = np.linspace(0, 1, 160)
    prof = (t**0.33) * (1 - t) ** 0.95
    prof = prof / prof.max()
    thick = 0.012 + 0.135 * prof
    xs_ = cx - L / 2 + t * L * 0.84
    lift = -t * L * 0.06  # 往右上
    top = cy + lift - thick * L * 0.85
    bot = cy + lift + thick * L * 0.95
    body = [(x, y) for x, y in zip(xs_, top)] + [
        (x, y) for x, y in zip(xs_[::-1], bot[::-1])
    ]
    tail_x, tail_y = xs_[-1], cy + lift[-1]
    tail = [
        (tail_x - 30, tail_y - 12),
        (tail_x + L * 0.05, tail_y - L * 0.08),
        (tail_x + L * 0.13, tail_y - L * 0.19),
        (tail_x + L * 0.09, tail_y - L * 0.03),
        (tail_x + L * 0.10, tail_y + L * 0.08),
        (tail_x + L * 0.02, tail_y + L * 0.02),
        (tail_x - 30, tail_y + 12),
    ]
    k1 = 88
    dorsal = [
        (xs_[k1] - L * 0.05, top[k1] + 8),
        (xs_[k1] + L * 0.03, top[k1] - L * 0.075),
        (xs_[k1] + L * 0.06, top[k1] - L * 0.07),
        (xs_[k1] + L * 0.05, top[k1] + 6),
    ]
    k2 = 42
    pect = [
        (xs_[k2] - L * 0.04, bot[k2] - 14),
        (xs_[k2] + L * 0.06, bot[k2] + L * 0.10),
        (xs_[k2] + L * 0.09, bot[k2] + L * 0.095),
        (xs_[k2] + L * 0.06, bot[k2] - 10),
    ]
    m_body = np.maximum.reduce(
        [
            poly_mask(body, blur=2.5),
            poly_mask(tail, blur=2.5),
            poly_mask(dorsal, blur=2.5),
            poly_mask(pect, blur=2.5),
        ]
    )
    # 背深腹淺
    rel = np.clip((yy - (cy - L * 0.10 - (xx - cx) * 0.07)) / (L * 0.16), 0, 1)
    skin = (
        c("#1d3a52")[None, None, :] * (1 - rel[..., None])
        + c("#8fb2c4")[None, None, :] * rel[..., None]
    )
    skin = skin * (0.9 + 0.2 * fbm(H, W, 80, 80, seed + 5)[..., None])
    # 白色斑點＋橫紋
    sp = np.zeros((H, W), np.uint8)
    for gx in range(0, W, 24):
        for gy in range(0, H, 22):
            cv2.circle(
                sp,
                (int(gx + r.uniform(-7, 7)), int(gy + r.uniform(-7, 7))),
                int(r.uniform(3, 5)),
                255,
                -1,
                cv2.LINE_AA,
            )
    spots = (
        cv2.GaussianBlur(sp.astype(np.float32) / 255, (0, 0), 0.9) * (1 - rel) * 0.85
    )
    skin = blend(skin, c("#dfeef5"), spots)
    img = blend(img, skin, m_body)
    # 水中霧化（整隻魚與水色混一點）
    img = blend(img, c("#1a6b96"), m_body * 0.18)
    # 懸浮粒子
    p = np.zeros((H, W), np.uint8)
    for _ in range(260):
        cv2.circle(
            p,
            (int(r.uniform(0, W)), int(r.uniform(0, H))),
            int(r.uniform(1, 3)),
            255,
            -1,
            cv2.LINE_AA,
        )
    img = (
        img
        + cv2.GaussianBlur(p.astype(np.float32) / 255, (0, 0), 1.2)[..., None] * 0.35
    )
    # 水槽底部岩石剪影
    rock = ridge(seed + 9, H * 0.97, H * 0.16, 220)
    img, _ = fill_below(img, rock, c("#051a2c"), feather=6)
    return finish(img, seed, vignette=0.45, bloom=0.3)


def ocean_iejima(seed=2):
    horizon = 0.47
    img = vgrad(
        [
            (0, c("#2f6fd0")),
            (0.30, c("#6ea6e6")),
            (horizon, c("#cfe6f7")),
            (1, c("#cfe6f7")),
        ]
    )
    img = sky_with_clouds(img, seed, horizon, cover=0.57, top=0.02)
    # 伊江島：平坦島身＋城山尖峰
    hx = H * horizon
    island = [
        (W * 0.52, hx + 2),
        (W * 0.56, hx - 10),
        (W * 0.66, hx - 14),
        (W * 0.70, hx - 16),
        (W * 0.715, hx - 58),
        (W * 0.73, hx - 60),
        (W * 0.745, hx - 18),
        (W * 0.84, hx - 12),
        (W * 0.90, hx + 2),
    ]
    img = blend(img, c("#6f8ea3"), poly_mask(island, blur=1.2))
    img = sea(img, horizon, c("#0c4f8a"), c("#1fb3b8"), seed, glint=0.35)
    # 淺灘翡翠色＋白沙
    ys = np.linspace(0, 1, H, dtype=np.float32)[:, None]
    shallow = smooth(0.70, 0.86, ys + (fbm(H, W, 240, 40, seed + 4) - 0.5) * 0.06)
    img = blend(img, c("#63d9c9"), shallow * 0.75)
    sand_line = H * (0.86 + 0.03 * (fbm(1, W, 300, 1, seed + 8)[0] - 0.5))
    foam = np.exp(-(((np.arange(H)[:, None] - sand_line[None, :]) / 7) ** 2))
    img, _ = fill_below(
        img,
        sand_line + 6,
        c("#f1e6cf"),
        feather=5,
        tex=0.93 + 0.1 * fbm(H, W, 40, 40, seed + 5),
    )
    img = img + foam[..., None] * 0.55
    # 右上角林投葉剪影
    leaves = np.zeros((H, W), np.float32)
    r = np.random.default_rng(seed)
    for i in range(9):
        ang = np.deg2rad(200 + i * 9 + r.uniform(-3, 3))
        L = r.uniform(380, 560)
        x0, y0 = W + 30, -30
        pts = []
        for k in range(30):
            s = k / 29
            px = x0 + np.cos(ang) * L * s
            py = y0 - np.sin(ang) * L * s + (s**2) * 120
            pts.append((px, py))
        poly = [(x, y - 14 * (1 - k / 29)) for k, (x, y) in enumerate(pts)] + [
            (x, y + 14 * (1 - k / 29)) for k, (x, y) in list(enumerate(pts))[::-1]
        ]
        leaves = np.maximum(leaves, poly_mask(poly, blur=1.5))
    img = blend(img, c("#1f3d1c"), leaves * 0.95)
    return finish(img, seed, vignette=0.25, bloom=0.15)


def manzamo_cliff(seed=3):
    horizon = 0.33
    img = vgrad([(0, c("#3b7fd8")), (horizon, c("#bcdcf5")), (1, c("#bcdcf5"))])
    img = sky_with_clouds(img, seed, horizon, cover=0.60, top=0.0)
    img = sea(img, horizon, c("#0a3f7e"), c("#1273a8"), seed, glint=0.22)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    # 懸崖：右側，頂部草地
    edge = W * 0.42 + (fbm(H, 1, 1, 60, seed + 3)[:, 0] - 0.5) * 60
    top_y = H * 0.40 + (fbm(1, W, 200, 1, seed + 5)[0] - 0.5) * 30
    cliff = (xx > edge[:, None]).astype(np.float32) * (yy > top_y[None, :]).astype(
        np.float32
    )
    cliff = cv2.GaussianBlur(cliff, (0, 0), 1.5)
    # 象鼻拱洞
    ax = float(edge[int(H * 0.85)]) + W * 0.075
    arch = ellipse_mask(ax, H * 0.95, W * 0.06, H * 0.22, blur=2.5)
    arch = np.maximum(arch, ellipse_mask(ax - W * 0.05, H * 0.99, W * 0.06, H * 0.10, blur=2.5))
    cliff = np.clip(cliff - arch, 0, 1)
    strata = fbm(H, W, 18, 140, seed + 6, octaves=4)
    rock = c("#8c7a62")[None, None, :] * (0.72 + 0.5 * strata[..., None])
    shade_x = np.clip((xx - edge[:, None]) / 180, 0, 1)
    rock = rock * (0.75 + 0.25 * shade_x[..., None])
    img = blend(img, rock, cliff)
    grass = cliff * (
        yy < top_y[None, :] + 34 + fbm(H, W, 30, 20, seed + 7) * 26
    ).astype(np.float32)
    img = blend(img, c("#4d7a33") * 1.0, cv2.GaussianBlur(grass, (0, 0), 1.2) * 0.95)
    # 崖腳白浪
    foam_band = (
        np.exp(-(((xx - edge[:, None]) / 16) ** 2))
        * (yy > H * 0.62)
        * fbm(H, W, 20, 12, seed + 9)
    )
    img = img + foam_band[..., None] * 0.6
    # 拱洞下的翡翠色海水
    img = blend(img, c("#2fb3b6"), arch * 0.45 * (yy > H * 0.84))
    # 崖面陰影與垂掛植物
    img = img * (1 - 0.25 * cliff * smooth(H * 0.45, H * 1.0, yy))[..., None]
    hang = cliff * smooth(0.62, 0.72, fbm(H, W, 26, 60, seed + 11)) * (yy < top_y[None, :] + 140)
    img = blend(img, c("#3f6a2b"), hang * 0.8)
    return finish(img, seed, vignette=0.3)


def naha_street_dusk(seed=4):
    img = vgrad(
        [
            (0, c("#1b2356")),
            (0.55, c("#5a3a6b")),
            (0.8, c("#b0665a")),
            (1, c("#3a2530")),
        ]
    )
    r = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    # 兩側建築（失焦）
    bld = np.zeros((H, W), np.float32)
    lights = np.zeros((H, W, 3), np.float32)
    for side in (0, 1):
        x = 0 if side == 0 else W * 0.62
        while (x < W * 0.38) if side == 0 else (x < W):
            bw = r.uniform(90, 180)
            bh = r.uniform(H * 0.25, H * 0.55)
            m = poly_mask(
                [
                    (x, H),
                    (x, H - bh),
                    (x + bw, H - bh - r.uniform(-20, 20)),
                    (x + bw, H),
                ],
                blur=4,
            )
            bld = np.maximum(bld, m)
            for _ in range(int(bw * bh / 3500)):
                wx, wy = r.uniform(x + 8, x + bw - 8), r.uniform(H - bh + 10, H - 30)
                col = c(r.choice(["#ffcf7a", "#ffb35c", "#ffe9b0", "#ff8f6b"]))
                wm = ellipse_mask(wx, wy, 6, 8, blur=2.5)
                lights += wm[..., None] * col * r.uniform(0.6, 1.0)
            x += bw + r.uniform(0, 12)
    img = blend(img, c("#1a1426"), bld * 0.92)
    img += lights
    # 散景光點
    bokeh = np.zeros((H, W, 3), np.float32)
    for _ in range(26):
        cx, cy = r.uniform(0, W), r.uniform(H * 0.15, H * 0.8)
        rad = r.uniform(22, 68)
        col = c(
            r.choice(["#ffb347", "#ffd27a", "#ff7fa6", "#8fe3ff", "#ffe7a3", "#ff9a5c"])
        )
        m = ellipse_mask(cx, cy, rad, rad, blur=2.5)
        m = cv2.GaussianBlur(m, (0, 0), 3.5)
        rim = np.clip(m - ellipse_mask(cx, cy, rad * 0.9, rad * 0.9, blur=4), 0, 1)
        bokeh += (m * 0.30 + rim * 0.10)[..., None] * col * r.uniform(0.5, 1.0)
    img = img + bokeh
    # 前景椰子樹剪影（清楚）
    tree = np.zeros((H, W), np.float32)
    tx = [W * 0.14 + 40 * np.sin(s * 1.6) + s * 30 for s in np.linspace(0, 1, 40)]
    ty = np.linspace(H * 1.02, H * 0.28, 40)
    trunk = [(x - 14 + 6 * s, y) for x, y, s in zip(tx, ty, np.linspace(0, 1, 40))] + [
        (x + 14 - 6 * s, y)
        for x, y, s in list(zip(tx, ty, np.linspace(0, 1, 40)))[::-1]
    ]
    tree = np.maximum(tree, poly_mask(trunk, blur=1))
    top = (tx[-1], ty[-1])
    for i in range(11):
        ang = np.deg2rad(i * 33 + r.uniform(-8, 8))
        L = r.uniform(200, 290)
        pts = []
        for k in range(24):
            s = k / 23
            pts.append(
                (
                    top[0] + np.cos(ang) * L * s,
                    top[1] - np.sin(ang) * L * s * 0.55 + (s**2) * L * 0.45,
                )
            )
        poly = [
            (x, y - 12 * np.sin(np.pi * k / 23)) for k, (x, y) in enumerate(pts)
        ] + [
            (x, y + 12 * np.sin(np.pi * k / 23))
            for k, (x, y) in list(enumerate(pts))[::-1]
        ]
        tree = np.maximum(tree, poly_mask(poly, blur=1))
    img = blend(img, c("#120d18"), tree)
    return finish(img, seed, vignette=0.35, bloom=0.5)


def sensoji_lantern(seed=5):
    img = vgrad([(0, c("#4f8fdc")), (0.6, c("#b5d3f2")), (1, c("#d7e4f0"))])
    img = sky_with_clouds(img, seed, 0.6, cover=0.62)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    # 屋頂與樑
    roof = poly_mask(
        [
            (-40, 0),
            (W + 40, 0),
            (W + 40, H * 0.17),
            (W * 0.5, H * 0.13),
            (-40, H * 0.17),
        ],
        blur=2,
    )
    img = blend(
        img, c("#2b2b30") * (0.85 + 0.3 * fbm(H, W, 12, 200, seed)[..., None]), roof
    )
    beam = poly_mask(
        [(-40, H * 0.15), (W + 40, H * 0.15), (W + 40, H * 0.22), (-40, H * 0.22)],
        blur=1.5,
    )
    img = blend(img, c("#b8261f"), beam)
    for x0 in (W * 0.02, W * 0.88):
        pil = poly_mask(
            [(x0, H * 0.2), (x0 + W * 0.10, H * 0.2), (x0 + W * 0.10, H), (x0, H)],
            blur=1.5,
        )
        shade = 0.75 + 0.35 * np.clip((xx - x0) / (W * 0.1), 0, 1)
        img = blend(img, c("#b3261e")[None, None, :] * shade[..., None], pil)
    # 大燈籠
    cx, cy, rx, ry = W * 0.5, H * 0.58, W * 0.25, H * 0.36
    m = ellipse_mask(cx, cy, rx, ry, blur=2)
    body = (np.abs(yy - cy) < ry * 0.86).astype(np.float32)
    lm = m * body
    u = np.clip((xx - cx) / rx, -1, 1)
    cyl = np.sqrt(np.clip(1 - u**2, 0, 1))
    ribs = 0.92 + 0.08 * np.cos((yy - cy) / 9.0)
    red = c("#d0281f")[None, None, :] * (0.45 + 0.65 * cyl[..., None]) * ribs[..., None]
    img = blend(img, red, lm)
    # 上下黑色木框
    for yc in (cy - ry * 0.86, cy + ry * 0.86):
        band = poly_mask(
            [
                (cx - rx * 0.62, yc - 26),
                (cx + rx * 0.62, yc - 26),
                (cx + rx * 0.62, yc + 26),
                (cx - rx * 0.62, yc + 26),
            ],
            blur=1.5,
        )
        img = blend(img, c("#1c1714") * (0.6 + 0.6 * cyl[..., None]), band)
    # 地面石板
    ground = poly_mask(
        [(-10, H * 0.92), (W + 10, H * 0.92), (W + 10, H + 10), (-10, H + 10)], blur=3
    )
    img = blend(
        img,
        c("#8d8a86") * (0.85 + 0.25 * fbm(H, W, 60, 12, seed + 3)[..., None]),
        ground,
    )
    return finish(img, seed, vignette=0.3)


def cherry_blossoms(seed=6):
    img = vgrad([(0, c("#3f86db")), (1, c("#a9cff2"))])
    r = np.random.default_rng(seed)
    branch = np.zeros((H, W), np.uint8)
    bl_canvas = np.zeros((H, W), np.uint8)

    def grow(x, y, ang, length, width, depth):
        for _ in range(int(length / 18)):
            nx = x + np.cos(ang) * 18
            ny = y + np.sin(ang) * 18
            cv2.line(
                branch,
                (int(x), int(y)),
                (int(nx), int(ny)),
                255,
                max(1, int(width)),
                cv2.LINE_AA,
            )
            x, y = nx, ny
            ang += r.uniform(-0.25, 0.25)
            width *= 0.965
            if depth > 0 and r.random() < 0.14:
                grow(
                    x,
                    y,
                    ang + r.choice([-1, 1]) * r.uniform(0.4, 0.9),
                    length * 0.55,
                    width * 0.7,
                    depth - 1,
                )
        for _ in range(int(40 + 30 * (3 - depth))):
            bx, by = x + r.normal(0, 55), y + r.normal(0, 45)
            rad = r.uniform(7, 15)
            cv2.circle(bl_canvas, (int(bx), int(by)), int(rad), int(255 * r.uniform(0.75, 1)), -1, cv2.LINE_AA)

    grow(-40, H * 0.15, 0.25, 900, 34, 3)
    grow(W + 40, H * 0.05, np.pi - 0.45, 700, 26, 3)
    grow(W * 0.3, -40, 1.1, 500, 18, 2)
    br = cv2.GaussianBlur(branch.astype(np.float32) / 255, (0, 0), 1.0)
    blossom = cv2.GaussianBlur(bl_canvas.astype(np.float32) / 255, (0, 0), 1.2)
    img = blend(img, c("#3a2a24"), br)
    tint = fbm(H, W, 40, 40, seed + 2)
    col = c("#f7c6d4")[None, None, :] * (0.85 + 0.25 * tint[..., None])
    img = blend(img, col, blossom)
    img = blend(img, c("#e690ac"), blossom * smooth(0.55, 0.8, tint) * 0.5)
    # 前景失焦大花團
    fg = np.zeros((H, W), np.float32)
    for _ in range(14):
        fx, fy = r.uniform(0, W), r.uniform(H * 0.7, H * 1.05)
        fg = np.maximum(
            fg, ellipse_mask(fx, fy, r.uniform(40, 90), r.uniform(40, 80), blur=18)
        )
    img = blend(img, c("#f3b8cb"), fg * 0.8)
    return finish(img, seed, vignette=0.22, bloom=0.2)


def lotus_pond(seed=7):
    horizon = 0.28
    img = vgrad([(0, c("#6aa4dc")), (horizon, c("#d5e7f3")), (1, c("#d5e7f3"))])
    tree_line = ridge(seed, H * horizon + 30, 120, 90)
    img, _ = fill_below(
        img,
        tree_line,
        c("#2f5a2c"),
        feather=3,
        tex=0.75 + 0.5 * fbm(H, W, 30, 30, seed + 1),
    )
    water_top = H * (horizon + 0.06)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    water = (yy > water_top).astype(np.float32)
    wcol = vgrad([(0, c("#5f7f6f")), (1, c("#23413a"))])
    wcol = wcol * (0.9 + 0.2 * fbm(H, W, 200, 10, seed + 2)[..., None])
    img = blend(img, wcol, water)
    r = np.random.default_rng(seed)
    order = sorted(
        [
            (r.uniform(water_top + 10, H + 60), r.uniform(-60, W + 60))
            for _ in range(120)
        ]
    )
    for y, x in order:
        t = (y - water_top) / (H - water_top)
        rx = 18 + 150 * t**1.3
        ry = rx * (0.28 + 0.25 * t)
        m = ellipse_mask(x, y, rx, ry, r.uniform(-8, 8), blur=1.2)
        leaf = c("#5c9a3c") * r.uniform(0.8, 1.15)
        rel = np.clip(np.sqrt(((xx - x) / rx) ** 2 + ((yy - y) / ry) ** 2), 0, 1)
        col = leaf[None, None, :] * (1.15 - 0.4 * rel[..., None])
        img = blend(img, col, m)
        img = blend(
            img, c("#c9e2a0"), ellipse_mask(x, y, rx * 0.08, ry * 0.08, blur=1) * m
        )
    for x, y, s in [
        (W * 0.30, H * 0.62, 38),
        (W * 0.72, H * 0.52, 26),
        (W * 0.58, H * 0.80, 46),
    ]:
        for k in range(7):
            a = -90 + (k - 3) * 22
            m = ellipse_mask(
                x + np.cos(np.deg2rad(a)) * s * 0.5,
                y + np.sin(np.deg2rad(a)) * s * 0.5,
                s * 0.30,
                s * 0.62,
                a + 90,
                blur=1,
            )
            img = blend(img, c("#f6a9c3") * (0.9 + 0.1 * (k % 2)), m)
        img = blend(img, c("#f1d15e"), ellipse_mask(x, y, s * 0.18, s * 0.12, blur=1))
    return finish(img, seed, vignette=0.28)


def sanxiantai_bridge(seed=8):
    horizon = 0.46
    img = vgrad(
        [
            (0, c("#6b93cf")),
            (0.3, c("#b8c9e6")),
            (horizon, c("#f6d2b6")),
            (1, c("#f6d2b6")),
        ]
    )
    img = sky_with_clouds(img, seed, horizon, cover=0.64, tint=c("#fff1e6"))
    hx = H * horizon
    isl = [
        (W * 0.66, hx + 4),
        (W * 0.70, hx - 40),
        (W * 0.78, hx - 95),
        (W * 0.86, hx - 70),
        (W * 0.95, hx - 30),
        (W * 1.02, hx + 4),
    ]
    img = blend(img, c("#34502f"), poly_mask(isl, blur=1.2))
    img = sea(img, horizon, c("#2d6f8f"), c("#0f4057"), seed, glint=0.3)
    # 八拱跨海步橋（由左前方延伸到右側島嶼，近大遠小）
    bridge = np.zeros((H, W), np.float32)
    x_near, x_far = -W * 0.05, W * 0.70
    y_near, y_far = H * 0.80, hx + 6
    n = 8
    for k in range(n):
        t0, t1 = k / n, (k + 1) / n
        f = lambda t: 1 - (1 - t) ** 1.6
        xa = x_near + (x_far - x_near) * f(t0)
        xb = x_near + (x_far - x_near) * f(t1)
        ya = y_near + (y_far - y_near) * f(t0)
        yb = y_near + (y_far - y_near) * f(t1)
        scale = 1 - 0.8 * f((t0 + t1) / 2)
        hgt = 190 * scale
        thick = max(6, 34 * scale)
        pts = []
        for s in np.linspace(0, 1, 30):
            px = xa + (xb - xa) * s
            py = ya + (yb - ya) * s - np.sin(np.pi * s) * hgt
            pts.append((px, py))
        poly = [(x, y - thick / 2) for x, y in pts] + [
            (x, y + thick / 2) for x, y in pts[::-1]
        ]
        bridge = np.maximum(bridge, poly_mask(poly, blur=1))
        deck = [
            (xa, ya - thick * 0.3),
            (xb, yb - thick * 0.3),
            (xb, yb + thick * 0.5),
            (xa, ya + thick * 0.5),
        ]
        bridge = np.maximum(bridge, poly_mask(deck, blur=1))
    img = blend(img, c("#e9e4dc"), bridge)
    img = blend(img, c("#b8452f"), bridge * 0.25)
    # 前景礁岩
    rock = ridge(seed + 3, H * 1.02, H * 0.12, 160)
    img, _ = fill_below(
        img, rock, c("#2c2a28"), feather=3, tex=0.7 + 0.6 * fbm(H, W, 20, 20, seed + 4)
    )
    return finish(img, seed, vignette=0.3, warm=0.03)


def sunrise_sea(seed=9):
    horizon = 0.56
    img = vgrad(
        [
            (0, c("#35477e")),
            (0.25, c("#8a6c9e")),
            (0.45, c("#f09a72")),
            (horizon, c("#ffd08a")),
            (1, c("#ffd08a")),
        ]
    )
    m, shade = clouds(seed, horizon - 0.04, top=0.05, cover=0.60)
    img = blend(img, c("#c77a86") * 1.0, m * 0.8)
    img = blend(img, c("#ffcf9e"), m * shade * 0.5)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    sx, sy = W * 0.58, H * horizon - 26
    d = np.sqrt((xx - sx) ** 2 + (yy - sy) ** 2)
    img = img + (np.exp(-((d / 220) ** 2)) * 0.45)[..., None] * c("#ffd9a0")
    img = blend(img, c("#fff3d6"), ellipse_mask(sx, sy, 34, 34, blur=2))
    img = sea(img, horizon, c("#6a4f6e"), c("#1d2440"), seed, glint=0.0)
    col = np.exp(-(((xx - sx) / (60 + (yy - H * horizon) * 0.5 + 1)) ** 2)) * (
        yy > H * horizon
    )
    sp = smooth(0.62, 0.78, fbm(H, W, 40, 5, seed + 3, octaves=3))
    img = img + (col * sp)[..., None] * c("#ffc27a") * 1.1
    island = [
        (W * 0.0, H * horizon + 2),
        (W * 0.06, H * horizon - 22),
        (W * 0.2, H * horizon - 12),
        (W * 0.26, H * horizon + 2),
    ]
    img = blend(img, c("#2a2238"), poly_mask(island, blur=1.2))
    return finish(img, seed, vignette=0.35, bloom=0.4)


def rice_fields(seed=10):
    horizon = 0.42
    img = vgrad([(0, c("#2d78d6")), (horizon, c("#bfe0f7")), (1, c("#bfe0f7"))])
    img = sky_with_clouds(img, seed, horizon - 0.08, cover=0.55, top=0.02)
    far = ridge(seed + 1, H * horizon - 10, 170, 260)
    img, _ = fill_below(img, far, c("#7d9bb5"), feather=2)
    near_m = ridge(seed + 2, H * horizon + 4, 90, 150)
    img, _ = fill_below(
        img,
        near_m,
        c("#4f7f63"),
        feather=2,
        tex=0.85 + 0.3 * fbm(H, W, 40, 40, seed + 3),
    )
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    fy = H * horizon + 8
    field = (yy > fy).astype(np.float32)
    vx = W * 0.52
    depth = np.clip((yy - fy) / (H - fy), 0.001, 1)
    u = (xx - vx) / depth  # 透視座標
    rows = 0.5 + 0.25 * np.sin(u / 26.0)
    paddies = fbm(H, W, 300, 30, seed + 4)
    green = (
        c("#6fb52e")[None, None, :]
        * (0.78 + 0.22 * rows[..., None])
        * (0.85 + 0.35 * paddies[..., None])
    )
    green = blend(green, c("#a8d45a"), smooth(0.6, 0.75, paddies) * 0.45)
    img = blend(img, green, field)
    # 田埂
    dikes = (np.abs(((u + 4000) % 900) - 450) < 6).astype(np.float32) * field
    img = blend(img, c("#7a8a4a"), cv2.GaussianBlur(dikes, (0, 0), 1.2) * 0.5)
    road = (np.abs(u) < 70).astype(np.float32) * field
    road = cv2.GaussianBlur(road, (0, 0), 1.2)
    img = blend(
        img, c("#b9b3a8") * (0.9 + 0.15 * fbm(H, W, 30, 8, seed + 6)[..., None]), road
    )
    # 路旁一棵樹
    tx, ty = W * 0.62, fy + 40
    img = blend(
        img,
        c("#3b2e22"),
        poly_mask(
            [(tx - 5, ty + 70), (tx + 5, ty + 70), (tx + 3, ty), (tx - 3, ty)], blur=1
        ),
    )
    canopy = fbm(H, W, 22, 22, seed + 7)
    cm = ellipse_mask(tx, ty - 10, 70, 48, blur=6) * smooth(0.35, 0.5, canopy)
    img = blend(img, c("#2f5e22") * (0.85 + 0.3 * canopy[..., None]), cm)
    return finish(img, seed, vignette=0.22)


def anping_sunset(seed=11):
    horizon = 0.60
    img = vgrad(
        [
            (0, c("#5a6ea8")),
            (0.3, c("#e2a07a")),
            (horizon, c("#ffc978")),
            (1, c("#ffc978")),
        ]
    )
    m, shade = clouds(seed, horizon - 0.05, top=0.08, cover=0.62, squash=5)
    img = blend(img, c("#b7707a"), m * 0.7)
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    sx, sy = W * 0.35, H * horizon - 60
    d = np.sqrt((xx - sx) ** 2 + (yy - sy) ** 2)
    img = img + (np.exp(-((d / 260) ** 2)) * 0.5)[..., None] * c("#ffe0a8")
    img = blend(img, c("#fff1cf"), ellipse_mask(sx, sy, 40, 40, blur=2))
    img = sea(img, horizon, c("#9a6a5e"), c("#3a2b35"), seed, glint=0.0)
    col = np.exp(-(((xx - sx) / (50 + (yy - H * horizon) * 0.4 + 1)) ** 2)) * (
        yy > H * horizon
    )
    sp = smooth(0.6, 0.76, fbm(H, W, 40, 5, seed + 3, octaves=3))
    img = img + (col * sp)[..., None] * c("#ffcc88")
    # 港邊小船與燈塔剪影
    hx = H * horizon
    dark = c("#231a24")
    for bx, bw in [(W * 0.62, 150), (W * 0.80, 110)]:
        img = blend(
            img,
            dark,
            poly_mask(
                [
                    (bx, hx + 30),
                    (bx + bw, hx + 30),
                    (bx + bw * 0.85, hx + 52),
                    (bx + bw * 0.12, hx + 52),
                ],
                blur=1,
            ),
        )
        img = blend(
            img,
            dark,
            poly_mask(
                [
                    (bx + bw * 0.45, hx + 30),
                    (bx + bw * 0.48, hx - 60),
                    (bx + bw * 0.51, hx + 30),
                ],
                blur=1,
            ),
        )
    img = blend(
        img,
        dark,
        poly_mask(
            [
                (W * 0.9, hx + 2),
                (W * 0.92, hx - 130),
                (W * 0.95, hx - 130),
                (W * 0.97, hx + 2),
            ],
            blur=1,
        ),
    )
    # 前景堤防
    img = blend(
        img,
        c("#1c1519"),
        poly_mask(
            [(-10, H * 0.86), (W + 10, H * 0.80), (W + 10, H + 10), (-10, H + 10)],
            blur=1.5,
        ),
    )
    return finish(img, seed, vignette=0.35, bloom=0.4)


SCENES = [
    ("01", aquarium_whale_shark),
    ("02", ocean_iejima),
    ("03", manzamo_cliff),
    ("04", naha_street_dusk),
    ("05", sensoji_lantern),
    ("06", cherry_blossoms),
    ("07", lotus_pond),
    ("08", sanxiantai_bridge),
    ("09", sunrise_sea),
    ("10", rice_fields),
    ("11", anping_sunset),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=OUT)
    ap.add_argument("--only")
    ap.add_argument("--sheet")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    thumbs = []
    for nn, fn in SCENES:
        path = os.path.join(a.out, f"{nn}.jpg")
        if a.only and nn not in a.only.split(","):
            if os.path.exists(path):
                thumbs.append(Image.open(path))
            continue
        img = fn()
        im = Image.fromarray((img * 255 + 0.5).astype(np.uint8))
        im.save(path, quality=86, optimize=True)
        thumbs.append(im)
        print("wrote", path, os.path.getsize(path) // 1024, "KB")
    if a.sheet:
        tw, th = 480, 360
        sheet = Image.new("RGB", (tw * 4 + 50, th * 3 + 40), (90, 90, 90))
        for i, im in enumerate(thumbs):
            sheet.paste(
                im.resize((tw, th)),
                (10 + (i % 4) * (tw + 10), 10 + (i // 4) * (th + 10)),
            )
        sheet.save(a.sheet)


if __name__ == "__main__":
    main()
