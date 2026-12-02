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

BRAND = (79, 107, 255)
BG = (11, 12, 15)
FG = (243, 245, 249)
FG_MUTED = (155, 163, 180)

FONT_SANS_BOLD = r"C:\Windows\Fonts\seguisb.ttf"
FONT_SANS = r"C:\Windows\Fonts\segoeui.ttf"
FONT_CJK = r"C:\Windows\Fonts\msyh.ttc"


def _font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size)


def build_screenshots() -> None:
    """两张手机截图 -> WebP。宽度保持 720（等于 2x 显示宽度）。"""
    for name in ("library", "reader_curl"):
        src = SRC / "screenshots" / f"{name}.png"
        dst = OUT_IMG / f"{name.replace('_', '-')}.webp"
        Image.open(src).convert("RGB").save(
            dst, "WEBP", quality=82, method=6
        )
        print(f"  {dst.relative_to(ROOT)}  {dst.stat().st_size // 1024} KB")


def build_icons() -> None:
    """应用图标 -> favicon / apple-touch-icon。"""
    icon = Image.open(SRC / "app_icon.png").convert("RGBA")
    for size, name in ((32, "favicon-32.png"), (180, "apple-touch-180.png")):
        icon.resize((size, size), Image.LANCZOS).save(OUT_ICON / name)
        print(f"  {(OUT_ICON / name).relative_to(ROOT)}")


def _phone_strip(height: int, width: int, radius: int) -> Image.Image:
    """把书架截图裁成圆角手机条：放到分享卡右缘，上下出血。"""
    shot = Image.open(SRC / "screenshots" / "library.png").convert("RGB")
    # 截图 720x1600，取中间一段避免顶部搜索栏被裁一半、底部被截断得难看。
    ratio = height / width
    crop_w = int(round(shot.height / ratio))
    left = (shot.width - crop_w) // 2
    shot = shot.crop((left, 0, left + crop_w, shot.height)).resize(
        (width, height), Image.LANCZOS
    )

    mask = Image.new("L", (width, height), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, width - 1, height - 1], radius, fill=255)
    strip = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    strip.paste(shot, (0, 0), mask)
    ImageDraw.Draw(strip).rounded_rectangle(
        [0, 0, width - 1, height - 1], radius, outline=(255, 255, 255, 40), width=2
    )
    return strip


def build_og() -> None:
    """1200x630 分享卡：深底 + 品牌光晕 + 图标字标 + 右缘手机截图。"""
    w, h = 1200, 630
    canvas = Image.new("RGB", (w, h), BG)

    # 左上角品牌光晕：径向衰减，避免大色块压住文字。
    yy, xx = np.mgrid[0:h, 0:w]
    dist = np.sqrt(((xx - 150) / 760) ** 2 + ((yy + 60) / 540) ** 2)
    alpha = np.clip(1.0 - dist, 0.0, 1.0)[..., None] ** 1.6
    glow = np.array(BG, dtype=np.float64) + (
        np.array(BRAND, dtype=np.float64) - np.array(BG, dtype=np.float64)
    ) * (0.55 * alpha)
    canvas = Image.fromarray(np.uint8(glow), "RGB")

    # 右侧手机条：故意出血到画布外，看起来是"露出来一角"而不是贴了一张图。
    phone = _phone_strip(height=820, width=380, radius=46)
    canvas.paste(phone, (868, -96), phone)

    draw = ImageDraw.Draw(canvas)
    icon = Image.open(SRC / "app_icon.png").convert("RGBA").resize((120, 120), Image.LANCZOS)
    canvas.paste(icon, (96, 104), icon)

    draw.text((244, 112), "Yomu", font=_font(FONT_SANS_BOLD, 84), fill=FG)
    draw.text(
        (96, 262),
        "Komga 的原生漫画阅读客户端",
        font=_font(FONT_CJK, 38),
        fill=FG_MUTED,
    )
    draw.text(
        (96, 330),
        "开源 · MIT · 无需登录即可浏览本地漫画",
        font=_font(FONT_CJK, 26),
        fill=(122, 130, 145),
    )

    # 三个短标签填一下中段留白，也顺手把卖点摆到明面上。
    chip_font = _font(FONT_CJK, 22)
    x = 96
    for label in ("三种阅读模式", "墨水屏专项", "离线优先"):
        box = draw.textbbox((0, 0), label, font=chip_font)
        chip_w = box[2] - box[0] + 40
        draw.rounded_rectangle(
            [x, 388, x + chip_w, 432], radius=22, outline=(255, 255, 255, 38), width=1
        )
        draw.text((x + 20, 400), label, font=chip_font, fill=FG_MUTED)
        x += chip_w + 12

    # 底部细线 + 域名，标记"这是哪来的"。
    draw.rectangle([(96, 496), (760, 497)], fill=(255, 255, 255, 26))
    draw.text(
        (96, 524),
        "yomu.yasai.site",
        font=_font(FONT_SANS, 28),
        fill=BRAND,
    )
    draw.text(
        (96, 566),
        "Android · iOS · E-Ink",
        font=_font(FONT_SANS, 24),
        fill=FG_MUTED,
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
