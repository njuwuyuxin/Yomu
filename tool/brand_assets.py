"""生成品牌标（App 启动/登录页 + 原生启动屏）所需的图片派生件。

唯一真源是 `docs/assets/app_icon.png`（512×512，圆角透明底；README 也在用）。
这里只做缩放与落位，不重新设计；改图标后重跑即可：

    python tool/brand_assets.py

产出（三处都必须是同一枚标，否则冷启动会看到跳变）：

- `apps/app/assets/branding/brand_mark.png`：Flutter 启动页 / 连接页；
- Android `drawable-*dpi/launch_logo.png`：`LaunchTheme` 窗口背景，112dp；
- iOS `LaunchImage*.png`：`LaunchScreen.storyboard`，112pt。

依赖：Pillow（开发期工具，不进 App 依赖）。
"""

from __future__ import annotations

import pathlib

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "docs" / "assets" / "app_icon.png"

FLUTTER_MARK = ROOT / "apps" / "app" / "assets" / "branding" / "brand_mark.png"
ANDROID_RES = ROOT / "apps" / "app" / "android" / "app" / "src" / "main" / "res"
IOS_LAUNCH = (
    ROOT
    / "apps"
    / "app"
    / "ios"
    / "Runner"
    / "Assets.xcassets"
    / "LaunchImage.imageset"
)

# 启动屏上品牌标的边长（dp / pt）。Flutter 与两个原生启动屏必须一致。
MARK_SIZE = 112

ANDROID_DENSITIES: dict[str, float] = {
    "mdpi": 1.0,
    "hdpi": 1.5,
    "xhdpi": 2.0,
    "xxhdpi": 3.0,
    "xxxhdpi": 4.0,
}

IOS_SCALES: dict[str, float] = {"": 1.0, "@2x": 2.0, "@3x": 3.0}


def _load_source() -> Image.Image:
    image = Image.open(SRC)
    if image.mode != "RGBA":
        image = image.convert("RGBA")
    if image.width != image.height:
        raise SystemExit(f"{SRC} 必须是正方形，实际 {image.size}")
    return image


def _resized(image: Image.Image, side: int) -> Image.Image:
    return image.resize((side, side), Image.LANCZOS)


def _save(image: Image.Image, path: pathlib.Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, "PNG", optimize=True)
    print(f"  {path.relative_to(ROOT)}  {image.width}x{image.height}")


def build_flutter(image: Image.Image) -> None:
    _save(_resized(image, 512), FLUTTER_MARK)


def build_android(image: Image.Image) -> None:
    for density, scale in ANDROID_DENSITIES.items():
        target = ANDROID_RES / f"drawable-{density}" / "launch_logo.png"
        _save(_resized(image, round(MARK_SIZE * scale)), target)


def build_ios(image: Image.Image) -> None:
    for suffix, scale in IOS_SCALES.items():
        target = IOS_LAUNCH / f"LaunchImage{suffix}.png"
        _save(_resized(image, round(MARK_SIZE * scale)), target)


def main() -> None:
    image = _load_source()
    print(f"源图 {SRC.relative_to(ROOT)}  {image.width}x{image.height}")
    build_flutter(image)
    build_android(image)
    build_ios(image)


if __name__ == "__main__":
    main()
