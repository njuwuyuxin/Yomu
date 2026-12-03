"""把 GitHub Release 附带的 `update-manifest.json` 同步成官网构建输入。

为什么需要这一步：官网是零 JS 静态站，下载按钮的地址必须在构建期就写进 HTML，
运行期没有脚本可以去问 GitHub「最新正式版是哪个」。所以「永远指向最新正式版」靠的是
发布钩子，而不是运行时探测：

1. `release.yml` 发布正式版并上传资产后，`sync-site` job 立刻跑本脚本，把 manifest 里
   **真实的** APK 下载地址固化到 `site/release-assets.json`，提交回 `main`；
2. `tool/site_build.py` 构建时读取该文件，替换 `__ANDROID_ARM64_APK_URL__` 占位符；
3. 同一个 job 再手动触发 `site.yml`（用 `GITHUB_TOKEN` 推的提交不会自动触发其他
   workflow），等 Pages 发布成功才算钩子完成。

预发布（pre-release）不更新官网主下载按钮：`prerelease: true` 时只打印跳过原因，
不写文件，所以站点永远指向最新的**正式**版本；重跑更旧 tag 时也不会把链接回退。

用法（仓库根目录）：
    python tool/sync_site_release.py --manifest update-manifest.json
    python tool/sync_site_release.py --manifest update-manifest.json --check
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_OUT = ROOT / "site" / "release-assets.json"

# 官网构建只用到主下载按钮，但四个架构的地址都固化下来：发布页与以后可能加的分架构
# 直链都只需要读同一个文件，不必再改 CI。
REQUIRED_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64", "universal")
PRIMARY_ABI = "arm64-v8a"
DOWNLOAD_URL_PREFIX = "https://github.com/"


class SyncError(RuntimeError):
    """manifest 与官网构建输入不满足约定时抛出。"""


def _require_text(value: object, field: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise SyncError(f"manifest 字段 {field} 必须是非空字符串")
    return value.strip()


def _validate_download_url(url: str, tag: str, abi: str) -> None:
    if not url.startswith(DOWNLOAD_URL_PREFIX):
        raise SyncError(f"{abi} 的下载地址必须指向 github.com: {url}")
    if f"/releases/download/{tag}/" not in url:
        raise SyncError(f"{abi} 的下载地址不是 {tag} 的 Release 资产: {url}")
    if not url.endswith(f"-android-{abi}.apk"):
        raise SyncError(f"{abi} 的下载地址不是该架构的 APK: {url}")


def build_payload(manifest: dict[str, object]) -> dict[str, object] | None:
    """把 Release manifest 收敛成官网构建输入；预发布返回 `None`（表示跳过）。"""
    if manifest.get("prerelease") is True:
        return None

    tag = _require_text(manifest.get("tag"), "tag")
    version = _require_text(manifest.get("version"), "version")
    if tag not in (version, f"v{version}"):
        raise SyncError(f"manifest 的 tag({tag}) 与 version({version}) 不一致")

    raw_android = manifest.get("android")
    if not isinstance(raw_android, dict):
        raise SyncError("manifest 字段 android 必须是对象")

    urls: dict[str, str] = {}
    for abi in REQUIRED_ABIS:
        entry = raw_android.get(abi)
        if not isinstance(entry, dict):
            raise SyncError(f"manifest 缺少 {abi} 架构的安装包记录")
        url = _require_text(entry.get("url"), f"android.{abi}.url")
        _validate_download_url(url, tag, abi)
        urls[abi] = url

    payload: dict[str, object] = {"tag": tag, "version": version}
    published_at = manifest.get("publishedAt")
    if isinstance(published_at, str) and published_at.strip():
        payload["publishedAt"] = published_at.strip()
    payload["downloadUrl"] = urls[PRIMARY_ABI]
    payload["android"] = urls
    return payload


def render_payload(payload: dict[str, object]) -> str:
    return json.dumps(payload, ensure_ascii=False, indent=2) + "\n"


def _display_path(path: pathlib.Path) -> str:
    """打印用路径：落在仓库内就显示相对路径，否则原样显示。

    `--out` 既可以是默认的绝对路径，也可以是 CI 里传的相对路径
    （`site/release-assets.json`）。对相对路径直接调用 `relative_to(ROOT)`
    会抛 `ValueError`——v0.2.7 的发版钩子就是这么挂的：文件已经写好，
    进程却在打印成功日志时崩掉，导致后面的提交与发布步骤整段跳过。
    """
    try:
        return path.resolve().relative_to(ROOT).as_posix()
    except (OSError, ValueError):
        return path.as_posix()


def _parse_version(text: object) -> tuple[int, ...] | None:
    """把 `0.2.6` 解析成可比较的元组；非纯数字版本返回 `None`。"""
    if not isinstance(text, str) or not re.fullmatch(r"\d+(?:\.\d+)*", text.strip()):
        return None
    return tuple(int(part) for part in text.strip().split("."))


def _read_synced_version(out_path: pathlib.Path) -> tuple[int, ...] | None:
    """读取当前已同步到官网的版本；缺失或损坏时返回 `None`（按需覆盖）。"""
    if not out_path.is_file():
        return None
    try:
        decoded = json.loads(out_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        return None
    if not isinstance(decoded, dict):
        return None
    return _parse_version(decoded.get("version"))


def load_manifest(path: pathlib.Path) -> dict[str, object]:
    if not path.is_file():
        raise SyncError(f"找不到 Release manifest: {path}")
    try:
        decoded = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise SyncError(f"{path} 不是合法 JSON: {exc}") from exc
    if not isinstance(decoded, dict):
        raise SyncError(f"{path} 顶层必须是 JSON 对象")
    return decoded


def sync(
    manifest_path: pathlib.Path, out_path: pathlib.Path, *, check: bool
) -> int:
    manifest = load_manifest(manifest_path)
    payload = build_payload(manifest)
    if payload is None:
        print(
            f"skip: {manifest.get('tag', '?')} 是预发布版本，"
            f"官网主下载按钮继续指向最新正式版 {_display_path(out_path)}"
        )
        return 0

    text = render_payload(payload)
    tag = payload["tag"]
    if check:
        if not out_path.is_file():
            raise SyncError(f"{out_path} 不存在，先不带 --check 跑一次生成")
        if out_path.read_text(encoding="utf-8") != text:
            raise SyncError(f"{out_path} 与 {tag} 的 Release 不一致，先同步再提交")
        print(f"in sync: {_display_path(out_path)} -> {tag}")
        return 0

    # 重跑旧 tag 的 Release 不能把官网下载按钮拉回旧版本。
    synced_version = _read_synced_version(out_path)
    new_version = _parse_version(payload["version"])
    if (
        synced_version is not None
        and new_version is not None
        and new_version < synced_version
    ):
        synced = ".".join(str(part) for part in synced_version)
        print(f"skip: {tag} 早于官网当前已同步的 v{synced}，不回退下载链接")
        return 0

    if out_path.is_file() and out_path.read_text(encoding="utf-8") == text:
        print(f"unchanged: {_display_path(out_path)} 已指向 {tag}")
        return 0

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(text, encoding="utf-8", newline="\n")
    print(f"updated: {_display_path(out_path)} -> {payload['downloadUrl']}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="把 Release 的 update-manifest.json 同步成官网下载链接输入"
    )
    parser.add_argument(
        "--manifest",
        type=pathlib.Path,
        required=True,
        help="Release 附带的 update-manifest.json 路径",
    )
    parser.add_argument(
        "--out",
        type=pathlib.Path,
        default=DEFAULT_OUT,
        help="输出的官网构建输入（默认 site/release-assets.json）",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="只校验输出是否已与 manifest 一致，不写文件",
    )
    args = parser.parse_args()

    try:
        return sync(args.manifest, args.out, check=args.check)
    except SyncError as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
