"""`tool/sync_site_release.py` 的回归测试。

重点钉住 v0.2.7 发版钩子事故：`release.yml` 的 `sync-site` job 用**相对路径**
`--out site/release-assets.json` 调用脚本，脚本写完文件后打印成功日志时对相对路径
调用 `relative_to(ROOT)`，抛 `ValueError` 让 job 失败——文件已经写好却没进到
「Commit and push」，官网下载按钮停在上一个版本。

运行（仓库根目录）：

    python3 -m unittest discover -s tool/tests -p "test_*.py"
"""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import pathlib
import tempfile
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "tool" / "sync_site_release.py"

_SPEC = importlib.util.spec_from_file_location("sync_site_release", SCRIPT_PATH)
assert _SPEC is not None and _SPEC.loader is not None
sync_site_release = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(sync_site_release)

_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64", "universal")


def _manifest(tag: str = "v0.2.7", *, prerelease: bool = False) -> dict[str, object]:
    """构造一份与 `release.yml` 生成结果同形的 manifest。"""
    version = tag[1:] if tag.startswith("v") else tag
    return {
        "tag": tag,
        "version": version,
        "prerelease": prerelease,
        "publishedAt": "2026-12-03T07:17:36Z",
        "android": {
            abi: {
                "url": (
                    "https://github.com/njuwuyuxin/Yomu/releases/download/"
                    f"{tag}/Yomu-{tag}-android-{abi}.apk"
                )
            }
            for abi in _ABIS
        },
    }


class DisplayPathTest(unittest.TestCase):
    """打印用路径不能因为 `--out` 是相对路径而抛异常。"""

    def test_relative_out_path_from_repo_root_is_relativized(self) -> None:
        previous = os.getcwd()
        try:
            os.chdir(REPO_ROOT)
            displayed = sync_site_release._display_path(
                pathlib.Path("site/release-assets.json")
            )
        finally:
            os.chdir(previous)
        self.assertEqual(displayed, "site/release-assets.json")

    def test_absolute_path_inside_repo_is_relativized(self) -> None:
        target = REPO_ROOT / "site" / "release-assets.json"
        self.assertEqual(
            sync_site_release._display_path(target), "site/release-assets.json"
        )

    def test_path_outside_repo_is_printed_as_is(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            target = pathlib.Path(tmp) / "release-assets.json"
            self.assertEqual(
                sync_site_release._display_path(target), target.as_posix()
            )


class SyncTest(unittest.TestCase):
    """同步行为与 CI 调用形状（相对 `--out`）保持一致。"""

    @staticmethod
    def _write_manifest(tmp: str, manifest: dict[str, object]) -> pathlib.Path:
        path = pathlib.Path(tmp) / "update-manifest.json"
        path.write_text(json.dumps(manifest, ensure_ascii=False), encoding="utf-8")
        return path

    @staticmethod
    def _run(
        manifest_path: pathlib.Path,
        out_path: pathlib.Path,
        *,
        check: bool = False,
    ) -> tuple[int, str]:
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            code = sync_site_release.sync(manifest_path, out_path, check=check)
        return code, buffer.getvalue()

    def test_relative_out_matches_ci_invocation(self) -> None:
        """CI 就是这么调的：cwd=仓库根、`--out site/release-assets.json`。"""
        with tempfile.TemporaryDirectory() as tmp:
            manifest_path = self._write_manifest(tmp, _manifest())
            previous = os.getcwd()
            try:
                os.chdir(tmp)
                code, output = self._run(
                    manifest_path, pathlib.Path("site/release-assets.json")
                )
            finally:
                os.chdir(previous)

            self.assertEqual(code, 0)
            self.assertIn("updated:", output)
            written = pathlib.Path(tmp) / "site" / "release-assets.json"
            self.assertTrue(written.is_file())
            payload = json.loads(written.read_text(encoding="utf-8"))
            self.assertEqual(payload["tag"], "v0.2.7")
            self.assertEqual(payload["version"], "0.2.7")
            self.assertTrue(
                payload["downloadUrl"].endswith(
                    "/v0.2.7/Yomu-v0.2.7-android-arm64-v8a.apk"
                )
            )

    def test_prerelease_skips_without_writing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            manifest_path = self._write_manifest(
                tmp, _manifest("v0.3.0-rc.1", prerelease=True)
            )
            previous = os.getcwd()
            try:
                os.chdir(tmp)
                code, output = self._run(
                    manifest_path, pathlib.Path("site/release-assets.json")
                )
            finally:
                os.chdir(previous)

            self.assertEqual(code, 0)
            self.assertIn("skip:", output)
            self.assertFalse(
                (pathlib.Path(tmp) / "site" / "release-assets.json").exists()
            )

    def test_older_release_does_not_roll_back(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out = pathlib.Path(tmp) / "site" / "release-assets.json"
            out.parent.mkdir(parents=True)
            newer = sync_site_release.build_payload(_manifest("v0.2.7"))
            out.write_text(
                sync_site_release.render_payload(newer), encoding="utf-8"
            )

            manifest_path = self._write_manifest(tmp, _manifest("v0.2.6"))
            code, output = self._run(manifest_path, out)

            self.assertEqual(code, 0)
            self.assertIn("不回退", output)
            self.assertEqual(
                json.loads(out.read_text(encoding="utf-8"))["version"], "0.2.7"
            )

    def test_rerun_is_unchanged_and_check_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            manifest_path = self._write_manifest(tmp, _manifest())
            out = pathlib.Path(tmp) / "site" / "release-assets.json"

            with self.assertRaises(sync_site_release.SyncError):
                self._run(manifest_path, out, check=True)

            self._run(manifest_path, out)
            code, output = self._run(manifest_path, out)
            self.assertEqual(code, 0)
            self.assertIn("unchanged:", output)

            code, output = self._run(manifest_path, out, check=True)
            self.assertEqual(code, 0)
            self.assertIn("in sync:", output)


class PayloadValidationTest(unittest.TestCase):
    def test_rejects_url_from_another_tag(self) -> None:
        manifest = _manifest()
        manifest["android"]["arm64-v8a"]["url"] = (  # type: ignore[index]
            "https://github.com/njuwuyuxin/Yomu/releases/download/"
            "v0.2.6/Yomu-v0.2.6-android-arm64-v8a.apk"
        )
        with self.assertRaises(sync_site_release.SyncError):
            sync_site_release.build_payload(manifest)

    def test_rejects_non_github_url(self) -> None:
        manifest = _manifest()
        manifest["android"]["x86_64"]["url"] = (  # type: ignore[index]
            "https://example.com/Yomu-v0.2.7-android-x86_64.apk"
        )
        with self.assertRaises(sync_site_release.SyncError):
            sync_site_release.build_payload(manifest)

    def test_rejects_missing_abi(self) -> None:
        manifest = _manifest()
        del manifest["android"]["universal"]  # type: ignore[index]
        with self.assertRaises(sync_site_release.SyncError):
            sync_site_release.build_payload(manifest)


if __name__ == "__main__":
    unittest.main()
