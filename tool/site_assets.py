"""生成官网（`site/`）用到的图片派生件。

原图只存在 `docs/assets/`（README 也在引用，不要搬动）。这里产出的是派生物：
截图 WebP、favicon、OG 分享卡。全部可随时重跑覆盖，所以不需要手工修图。

用法（仓库根目录）：

    python tool/site_assets.py

依赖：Pillow + numpy（开发期工具，不进 App 依赖）。
"""

from __future__ import annotations

import pathlib

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "docs" / "assets"
OUT_IMG = ROOT / "site" / "assets" / "img"
OUT_ICON = ROOT / "site" / "assets" / "icon"

# 色值与 site/DESIGN.md（theme:coral 定制版）一致：暖棉纸、墨色、朱红印章
DESK = (237, 233, 226)
COTTON = (251, 249, 245)
INK = (34, 30, 27)
INK_2 = (62, 55, 51)
MUTED = (106, 98, 92)
RULE = (212, 206, 198)
SEAL = (184, 70, 37)

FONT_SANS_BOLD = r"C:\Windows\Fonts\seguisb.ttf"
FONT_SANS = r"C:\Windows\Fonts\segoeui.ttf"
FONT_CJK_BOLD = r"C:\Windows\Fonts\msyhbd.ttc"
FONT_CJK = r"C:\Windows\Fonts\msyh.ttc"


def _font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size)


def _clean_screenshot(src: pathlib.Path) -> Image.Image:
    """将带透明圆角与 2px 灰描边的真机截图还原为全出血直角画布。

    `docs/assets/screenshots/*.png` 为 README 展示预裁了约 45px 透明圆角与 2px 浅灰描边。
    直接 `.convert("RGB")` 会把透明像素 `[0,0,0,0]` 压成纯黑四角，在官网的棉纸画框
    （`.shot-mount` 同心圆角 + `superellipse(1.25)`）裁剪下露出一圈黑边与重影描边。
    这里对有效屏幕区域向内腐蚀 2px 去掉预烘焙圆角与描边，再沿列/行就近外延补齐四角，
    把最终圆角与 0.5px 细线完全交给 CSS（或 OG 画框遮罩）统一裁剪。
    """
    im = Image.open(src)
    if im.mode != "RGBA":
        return im.convert("RGB")

    arr = np.array(im)
    alpha = arr[:, :, 3]
    if not (alpha < 255).any():
        return im.convert("RGB")

    h, w = alpha.shape
    pad = 2
    padded = np.zeros((h + pad * 2, w + pad * 2), dtype=bool)
    padded[pad:-pad, pad:-pad] = alpha == 255

    # 5x5 腐蚀：同时剥离透明圆角与紧贴轮廓内侧的 2px 灰描边
    valid = np.ones((h, w), dtype=bool)
    for dy in range(-pad, pad + 1):
        for dx in range(-pad, pad + 1):
            valid &= padded[pad + dy : pad + dy + h, pad + dx : pad + dx + w]

    rgb = arr[:, :, :3].copy()

    # 第一步：按列向上/向下外延，既保留书架底部封面列边缘，又能无痕填满四角
    valid_cols = np.where(valid.any(axis=0))[0]
    for x in valid_cols:
        ys = np.where(valid[:, x])[0]
        y_top, y_bot = int(ys[0]), int(ys[-1])
        if y_top > 0:
            rgb[:y_top, x] = rgb[y_top, x]
        if y_bot < h - 1:
            rgb[y_bot + 1 :, x] = rgb[y_bot, x]

    # 第二步：向外延补齐左右两侧 2px 描边列
    left_col, right_col = int(valid_cols[0]), int(valid_cols[-1])
    if left_col > 0:
        rgb[:, :left_col] = rgb[:, left_col : left_col + 1]
    if right_col < w - 1:
        rgb[:, right_col + 1 :] = rgb[:, right_col : right_col + 1]

    return Image.fromarray(rgb, "RGB")


def build_screenshots() -> None:
    """真机与平板静态截图 -> WebP。手机截图宽度保持 720（2x 显示宽度）。"""
    for name in (
        "library",
        "reader_curl",
        "local_center",
        "series_detail",
        "eink_shelf",
        "spread_curl",
    ):
        src = SRC / "screenshots" / f"{name}.png"
        dst = OUT_IMG / f"{name.replace('_', '-')}.webp"
        _clean_screenshot(src).save(dst, "WEBP", quality=84, method=6)
        print(f"  {dst.relative_to(ROOT)}  {dst.stat().st_size // 1024} KB")


def build_icons() -> None:
    """应用图标 -> favicon / apple-touch-icon。"""
    icon = Image.open(SRC / "app_icon.png").convert("RGBA")
    for size, name in ((32, "favicon-32.png"), (180, "apple-touch-180.png")):
        icon.resize((size, size), Image.LANCZOS).save(OUT_ICON / name)
        print(f"  {(OUT_ICON / name).relative_to(ROOT)}")


def _mounted_shot(height: int, width: int, pad: int, radius: int) -> Image.Image:
    """把书架截图装裱在棉纸画框里：同心圆角，右侧轻投射阴影。"""
    inner_w = width - pad * 2
    inner_h = height - pad * 2
    shot = _clean_screenshot(SRC / "screenshots" / "library.png")
    ratio = inner_h / inner_w
    crop_w = int(round(shot.height / ratio))
    left = max(0, (shot.width - crop_w) // 2)
    shot = shot.crop((left, 0, min(shot.width, left + crop_w), shot.height)).resize(
        (inner_w, inner_h), Image.LANCZOS
    )

    inner_r = max(4, radius - pad)
    inner_mask = Image.new("L", (inner_w, inner_h), 0)
    ImageDraw.Draw(inner_mask).rounded_rectangle(
        [0, 0, inner_w - 1, inner_h - 1], inner_r, fill=255
    )

    mount = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    ImageDraw.Draw(mount).rounded_rectangle(
        [0, 0, width - 1, height - 1],
        radius,
        fill=(*COTTON, 255),
        outline=(*RULE, 255),
        width=2,
    )
    mount.paste(shot, (pad, pad), inner_mask)
    return mount


def build_og() -> None:
    """1200x630 分享卡：暖棉纸底 + 左侧日光 + 图标字标 + 右侧装裱截图。"""
    w, h = 1200, 630

    # 左侧柔和日光渐变（呼应 theme:coral 毡桌底色，不用暗底霓虹光晕）
    yy, xx = np.mgrid[0:h, 0:w]
    dist = np.sqrt(((xx - 120) / 960) ** 2 + ((yy - 160) / 680) ** 2)
    t = np.clip(1.0 - dist, 0.0, 1.0)[..., None] ** 1.4
    bg = np.array(DESK, dtype=np.float64) + (
        np.array(COTTON, dtype=np.float64) - np.array(DESK, dtype=np.float64)
    ) * (0.75 * t)
    canvas = Image.fromarray(np.uint8(bg), "RGB")

    # 右侧棉纸装裱书架图，上下适度出血
    card_w, card_h = 376, 796
    card_x, card_y = 856, -68
    # 单一左光投射阴影
    shadow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        [card_x + 14, card_y + 14, card_x + card_w + 14, card_y + card_h + 14],
        34,
        fill=(55, 46, 38, 34),
    )
    canvas = Image.alpha_composite(canvas.convert("RGBA"), shadow).convert("RGB")
    mount = _mounted_shot(height=card_h, width=card_w, pad=12, radius=32)
    canvas.paste(mount, (card_x, card_y), mount)

    draw = ImageDraw.Draw(canvas)
    icon = (
        Image.open(SRC / "app_icon.png")
        .convert("RGBA")
        .resize((88, 88), Image.LANCZOS)
    )
    canvas.paste(icon, (88, 88), icon)

    draw.text((196, 98), "Yomu", font=_font(FONT_SANS_BOLD, 62), fill=INK)

    draw.text(
        (88, 224),
        "打开即读的原生漫画客户端",
        font=_font(FONT_CJK_BOLD, 48),
        fill=INK,
    )
    draw.text(
        (88, 298),
        "本地书库免登录，支持 WebDAV、SMB 与多台 Komga 服务器",
        font=_font(FONT_CJK, 26),
        fill=INK_2,
    )
    draw.text(
        (88, 342),
        "单页 / 双页 / 条漫排版，真实卷页与电子墨水屏专项优化",
        font=_font(FONT_CJK, 24),
        fill=MUTED,
    )

    # 底部细线与网址
    draw.rectangle([(88, 486), (760, 487)], fill=RULE)
    draw.text(
        (88, 514),
        "yomu.yasai.site",
        font=_font(FONT_SANS_BOLD, 28),
        fill=SEAL,
    )
    draw.text(
        (88, 554),
        "Android / iOS / E-Ink    MIT Open Source",
        font=_font(FONT_SANS, 22),
        fill=MUTED,
    )

    dst = OUT_IMG / "og.png"
    canvas.save(dst, "PNG", optimize=True)
    print(f"  {dst.relative_to(ROOT)}  {dst.stat().st_size // 1024} KB")


def main() -> None:
    OUT_IMG.mkdir(parents=True, exist_ok=True)
    OUT_ICON.mkdir(parents=True, exist_ok=True)
    print("screenshots:")
    build_screenshots()
    print("icons:")
    build_icons()
    print("og:")
    build_og()


if __name__ == "__main__":
    main()
