"""构建与校验 Yomu 官网静态产物（`site/` -> `build/site/`）。

为什么单独写脚本而不是在 workflow 里手写 `sed`：
1. 本地预览与 GitHub Actions 共用同一套替换、过滤与校验逻辑，避免漂移；
2. 把可发布文件拷贝到干净的输出目录，自动排除 `README.md`、`DESIGN.md` 等仓库说明文档，
   不会原位污染 `site/`，也不会把仓库文档误发到线上域名；
3. 发布前静态校验：版本号/域名占位符清零、CNAME 与 origin 一致、站内根绝对路径存在、
   零 JS 与零第三方资源请求、JSON-LD 与 sitemap.xml 合法性；
4. 主下载按钮必须指向最新正式版 APK：地址从 `site/release-assets.json` 读取，
   该文件由 `tool/sync_site_release.py` 在每次正式发版后从 Release manifest 生成，
   发布钩子见 `docs/ci.md` §6.4。

用法（仓库根目录）：
    python tool/site_build.py --out build/site --origin https://yomu.yasai.site --check
    python tool/site_build.py --serve 8080
"""

from __future__ import annotations

import argparse
import datetime as dt
import functools
import http.server
import json
import pathlib
import re
import shutil
import subprocess
import sys
import urllib.parse
import xml.etree.ElementTree as ET
from html.parser import HTMLParser

ROOT = pathlib.Path(__file__).resolve().parent.parent
SITE_SRC = ROOT / "site"
PUBSPEC = ROOT / "apps" / "app" / "pubspec.yaml"
RELEASE_ASSETS = SITE_SRC / "release-assets.json"

# 主下载按钮用的架构：绝大多数现代 Android 手机、平板与墨水屏。
PRIMARY_ABI = "arm64-v8a"

# 这些仓库内文档/构建输入只供开发者阅读，不打包进 GitHub Pages 产物。
EXCLUDED_TOP_FILES = frozenset({"README.md", "DESIGN.md", "release-assets.json"})
EXCLUDED_PREFIXES = ("DESIGN.md.bak-",)

# 允许执行占位符替换的文本后缀
TEXT_EXTENSIONS = frozenset({".html", ".xml", ".txt", ".json", ".webmanifest"})

PLACEHOLDERS = (
    "__SITE_ORIGIN__",
    "__VERSION__",
    "__LASTMOD__",
    "__ANDROID_ARM64_APK_URL__",
)


def read_version() -> str:
    """从 apps/app/pubspec.yaml 读取语义版本号（去掉 +build）。"""
    text = PUBSPEC.read_text(encoding="utf-8")
    match = re.search(r"^version:\s*([^\s#]+)", text, re.MULTILINE)
    if not match:
        raise RuntimeError(f"无法在 {PUBSPEC} 中找到 version 字段")
    raw = match.group(1).strip()
    return raw.split("+", 1)[0]


def read_lastmod() -> str:
    """读取最近一次修改 site/ 或 pubspec.yaml 的日期，失败时退回 UTC 当天。"""
    try:
        out = subprocess.check_output(
            [
                "git",
                "log",
                "-1",
                "--format=%cs",
                "--",
                "site",
                "apps/app/pubspec.yaml",
            ],
            cwd=ROOT,
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}", out):
            return out
    except (OSError, subprocess.SubprocessError):
        pass
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")


def read_download_url() -> str:
    """读取最新正式版的 arm64-v8a APK 直链（由 tool/sync_site_release.py 生成）。"""
    rel = RELEASE_ASSETS.relative_to(ROOT).as_posix()
    if not RELEASE_ASSETS.is_file():
        raise RuntimeError(
            f"找不到 {rel}：先跑 python tool/sync_site_release.py --manifest <update-manifest.json>"
        )
    try:
        data = json.loads(RELEASE_ASSETS.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{rel} 不是合法 JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise RuntimeError(f"{rel} 顶层必须是 JSON 对象")

    android = data.get("android")
    url = data.get("downloadUrl")
    if not isinstance(url, str):
        url = android.get(PRIMARY_ABI) if isinstance(android, dict) else None
    if not isinstance(url, str) or not url.strip():
        raise RuntimeError(f"{rel} 缺少 downloadUrl / android.{PRIMARY_ABI}")
    url = url.strip()

    tag = data.get("tag")
    expected_suffix = f"-android-{PRIMARY_ABI}.apk"
    if not url.startswith("https://github.com/"):
        raise RuntimeError(f"{rel} 的下载地址必须指向 github.com: {url}")
    if not url.endswith(expected_suffix):
        raise RuntimeError(f"{rel} 的下载地址必须以 {expected_suffix} 结尾: {url}")
    if (
        isinstance(tag, str)
        and tag.strip()
        and f"/releases/download/{tag.strip()}/" not in url
    ):
        raise RuntimeError(f"{rel} 的下载地址不属于 tag {tag}: {url}")
    return url


def _should_exclude(rel: pathlib.PurePosixPath) -> bool:
    if len(rel.parts) == 1:
        name = rel.parts[0]
        if name in EXCLUDED_TOP_FILES:
            return True
        if any(name.startswith(prefix) for prefix in EXCLUDED_PREFIXES):
            return True
    for part in rel.parts:
        if part.startswith(".") and part not in {".nojekyll", ".well-known"}:
            return True
    return False


def build_site(
    out_dir: pathlib.Path,
    origin: str,
    version: str,
    lastmod: str,
    download_url: str,
) -> list[pathlib.Path]:
    """将 site/ 拷贝到 out_dir，并替换占位符。"""
    clean_origin = origin.rstrip("/")
    if out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    written: list[pathlib.Path] = []
    for src_path in sorted(SITE_SRC.rglob("*")):
        rel = pathlib.PurePosixPath(src_path.relative_to(SITE_SRC).as_posix())
        if _should_exclude(rel):
            continue
        dst_path = out_dir / pathlib.Path(*rel.parts)
        if src_path.is_dir():
            dst_path.mkdir(parents=True, exist_ok=True)
            continue
        dst_path.parent.mkdir(parents=True, exist_ok=True)
        if src_path.suffix.lower() in TEXT_EXTENSIONS:
            content = src_path.read_text(encoding="utf-8")
            content = (
                content.replace("__SITE_ORIGIN__", clean_origin)
                .replace("__VERSION__", version)
                .replace("__LASTMOD__", lastmod)
                .replace("__ANDROID_ARM64_APK_URL__", download_url)
            )
            dst_path.write_text(content, encoding="utf-8", newline="\n")
        else:
            shutil.copy2(src_path, dst_path)
        written.append(dst_path)
    return written


class _HtmlInspector(HTMLParser):
    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.html_lang: str | None = None
        self.has_title = False
        self.has_description = False
        self.in_title = False
        self.title_text = ""
        self.in_script = False
        self.script_type: str | None = None
        self.script_src: str | None = None
        self.script_buf: list[str] = []
        self.scripts: list[tuple[str | None, str | None, str]] = []
        self.refs: list[tuple[str, str, str]] = []  # (tag, attr, value)
        self.link_rels: list[tuple[str, str]] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        amap = {k.lower(): (v or "") for k, v in attrs}
        t = tag.lower()
        if t == "html" and "lang" in amap:
            self.html_lang = amap["lang"].strip()
        elif t == "title":
            self.in_title = True
        elif t == "meta" and amap.get("name", "").lower() == "description":
            if amap.get("content", "").strip():
                self.has_description = True
        elif t == "script":
            self.in_script = True
            self.script_type = amap.get("type", "").strip().lower() or None
            self.script_src = amap.get("src", "").strip() or None
            self.script_buf = []
        if t in {"a", "link"} and "href" in amap:
            self.refs.append((t, "href", amap["href"].strip()))
        if t == "link" and "href" in amap:
            self.link_rels.append((amap.get("rel", "").lower(), amap["href"].strip()))
        if t in {"img", "source", "script", "iframe"} and "src" in amap:
            self.refs.append((t, "src", amap["src"].strip()))
        if t in {"img", "source"} and "srcset" in amap:
            for item in amap["srcset"].split(","):
                parts = item.strip().split()
                if parts:
                    self.refs.append((t, "srcset", parts[0]))

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t == "title":
            self.in_title = False
            if self.title_text.strip():
                self.has_title = True
        elif t == "script" and self.in_script:
            self.in_script = False
            self.scripts.append(
                (self.script_type, self.script_src, "".join(self.script_buf))
            )

    def handle_data(self, data: str) -> None:
        if self.in_title:
            self.title_text += data
        if self.in_script:
            self.script_buf.append(data)


def _resolve_root_path(out_dir: pathlib.Path, url_path: str) -> bool:
    """检查根绝对路径（如 /assets/css/site.css 或 /en/）在构建产物中是否存在。"""
    clean = url_path.split("#", 1)[0].split("?", 1)[0]
    if not clean.startswith("/"):
        return False
    rel = clean.lstrip("/")
    if not rel:
        return (out_dir / "index.html").is_file()
    candidate = out_dir / rel
    if candidate.is_file():
        return True
    if candidate.is_dir() and (candidate / "index.html").is_file():
        return True
    if clean.endswith("/") and (out_dir / rel / "index.html").is_file():
        return True
    return False


def check_site(
    out_dir: pathlib.Path,
    origin: str,
    *,
    check_cname: bool,
    download_url: str,
) -> list[str]:
    """对构建产物执行完整发布前门禁，返回错误列表。"""
    errors: list[str] = []
    parsed_origin = urllib.parse.urlparse(origin)
    download_pages = frozenset({"index.html", "en/index.html"})

    # 1. 必备文件检查
    for required in (
        "index.html",
        "en/index.html",
        "404.html",
        "robots.txt",
        "sitemap.xml",
        ".nojekyll",
        "CNAME",
    ):
        if not (out_dir / required).is_file():
            errors.append(f"缺少必备发布文件: {required}")

    # 2. 不得泄露仓库说明文档与构建输入
    for forbidden in ("README.md", "DESIGN.md", "release-assets.json"):
        if (out_dir / forbidden).exists():
            errors.append(f"不应把仓库文档/构建输入发布到线上产物: {forbidden}")

    # 3. CNAME 与 origin 域名一致（本地 localhost 预览跳过）
    cname_path = out_dir / "CNAME"
    if check_cname and cname_path.is_file():
        cname = cname_path.read_text(encoding="utf-8").strip()
        if cname != parsed_origin.hostname:
            errors.append(
                f"site/CNAME ({cname!r}) 与 SITE_ORIGIN 主机 ({parsed_origin.hostname!r}) 不一致"
            )

    # 4. 占位符清零检查
    for path in sorted(out_dir.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in TEXT_EXTENSIONS:
            continue
        rel = path.relative_to(out_dir).as_posix()
        text = path.read_text(encoding="utf-8")
        for token in PLACEHOLDERS:
            if token in text:
                errors.append(f"{rel}: 存在未替换占位符 {token}")

    # 5. HTML 语义、零 JS、零第三方资源请求与根绝对路径校验
    for html_path in sorted(out_dir.rglob("*.html")):
        rel = html_path.relative_to(out_dir).as_posix()
        inspector = _HtmlInspector()
        inspector.feed(html_path.read_text(encoding="utf-8"))

        if not inspector.html_lang:
            errors.append(f"{rel}: <html> 缺少 lang 属性")
        if not inspector.has_title:
            errors.append(f"{rel}: 缺少非空 <title>")
        if not inspector.has_description:
            errors.append(f"{rel}: 缺少 meta description")

        # 零 JS 约束：仅允许 application/ld+json，且必须为合法 JSON
        for stype, ssrc, body in inspector.scripts:
            if ssrc or stype != "application/ld+json":
                errors.append(f"{rel}: 违反零 JS 约定，出现非法 <script> (type={stype!r}, src={ssrc!r})")
                continue
            try:
                json.loads(body)
            except json.JSONDecodeError as exc:
                errors.append(f"{rel}: JSON-LD 解析失败: {exc}")

        # 禁止第三方样式/图标/预连接请求
        for rel_attr, href in inspector.link_rels:
            if any(
                k in rel_attr
                for k in ("stylesheet", "preload", "preconnect", "dns-prefetch", "icon")
            ):
                if href.startswith(("http://", "https://", "//")):
                    errors.append(f"{rel}: 禁止外部资源请求 <link rel={rel_attr!r} href={href!r}>")

        # 站内路径一律根绝对路径且必须指向真实产物
        for tag, attr, val in inspector.refs:
            if not val or val.startswith(("#", "mailto:", "tel:")):
                continue
            if val.startswith(("http://", "https://")):
                if tag in {"img", "source"}:
                    errors.append(f"{rel}: 禁止外链媒体 <{tag} {attr}={val!r}>")
                continue
            if not val.startswith("/"):
                errors.append(f"{rel}: 站内引用必须使用根绝对路径，发现 <{tag} {attr}={val!r}>")
                continue
            if not _resolve_root_path(out_dir, val):
                errors.append(f"{rel}: 断链 <{tag} {attr}={val!r}> 在输出目录中不存在")

        # 主下载按钮必须直连最新正式版 APK（不是 Release 页面，也不能是别的架构）
        if rel in download_pages:
            anchors = {
                val
                for tag, attr, val in inspector.refs
                if tag == "a" and attr == "href"
            }
            if download_url not in anchors:
                errors.append(
                    f"{rel}: 主下载按钮没有直连最新正式版 APK，缺少 <a href={download_url!r}>"
                )

    # 6. CSS 禁止外部 @import / url(http...)
    for css_path in sorted(out_dir.rglob("*.css")):
        rel = css_path.relative_to(out_dir).as_posix()
        css = css_path.read_text(encoding="utf-8")
        if re.search(r"@import\b", css, re.IGNORECASE):
            errors.append(f"{rel}: 禁止使用 CSS @import")
        if re.search(r"url\(\s*['\"]?(?:https?:)?//", css, re.IGNORECASE):
            errors.append(f"{rel}: 禁止在 CSS 中引用外部 URL")

    # 7. sitemap.xml 与 robots.txt 校验
    sitemap_path = out_dir / "sitemap.xml"
    if sitemap_path.is_file():
        try:
            tree = ET.fromstring(sitemap_path.read_text(encoding="utf-8"))
            ns = {"sm": "http://www.sitemaps.org/schemas/sitemap/0.9"}
            locs = [el.text.strip() for el in tree.findall(".//sm:loc", ns) if el.text]
            if not locs:
                errors.append("sitemap.xml: 未找到任何 <loc>")
            for loc in locs:
                if not loc.startswith(origin.rstrip("/") + "/"):
                    errors.append(f"sitemap.xml: <loc> {loc!r} 与 origin {origin!r} 不匹配")
                else:
                    path_part = loc[len(origin.rstrip("/")) :]
                    if not _resolve_root_path(out_dir, path_part):
                        errors.append(f"sitemap.xml: <loc> 目标 {path_part!r} 不存在")
        except ET.ParseError as exc:
            errors.append(f"sitemap.xml XML 语法错误: {exc}")

    robots_path = out_dir / "robots.txt"
    if robots_path.is_file():
        robots = robots_path.read_text(encoding="utf-8")
        expected_line = f"Sitemap: {origin.rstrip('/')}/sitemap.xml"
        if expected_line not in robots:
            errors.append(f"robots.txt 缺少预期行: {expected_line!r}")

    return errors


def serve_dir(out_dir: pathlib.Path, port: int) -> None:
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(out_dir))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), handler)
    print(f"Serving {out_dir} at http://127.0.0.1:{port}/ (Ctrl+C to stop)")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


def main() -> int:
    parser = argparse.ArgumentParser(description="构建并校验 Yomu 官网静态产物")
    parser.add_argument(
        "--out",
        type=pathlib.Path,
        default=ROOT / "build" / "site",
        help="输出目录（默认 build/site）",
    )
    parser.add_argument(
        "--origin",
        default="https://yomu.yasai.site",
        help="线上站点根地址（不含尾部斜杠）",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="构建后执行完整校验（断链、占位符、CNAME、零 JS/第三方请求、XML/JSON-LD、主下载直链）",
    )
    parser.add_argument(
        "--serve",
        type=int,
        default=0,
        help="构建完成后在指定端口启动本地预览（如 --serve 8080）",
    )
    args = parser.parse_args()

    version = read_version()
    lastmod = read_lastmod()
    download_url = read_download_url()
    origin = f"http://127.0.0.1:{args.serve}" if args.serve else args.origin

    files = build_site(
        args.out,
        origin=origin,
        version=version,
        lastmod=lastmod,
        download_url=download_url,
    )
    print(
        f"built {len(files)} files -> {args.out} "
        f"(version={version}, origin={origin}, lastmod={lastmod})"
    )
    print(f"download: {download_url}")

    if args.check or args.serve:
        errors = check_site(
            args.out,
            origin=origin,
            check_cname=(args.serve == 0),
            download_url=download_url,
        )
        if errors:
            for err in errors:
                print(f"::error::{err}", file=sys.stderr)
            print(f"site check failed with {len(errors)} error(s).", file=sys.stderr)
            return 1
        print("site check passed (0 errors).")

    if args.serve:
        serve_dir(args.out, args.serve)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
