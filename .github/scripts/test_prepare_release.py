#!/usr/bin/env python3
"""Unit tests for .github/scripts/prepare_release.py."""

from __future__ import annotations

import argparse
import contextlib
import hashlib
import io
import os
import stat
import sys
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import prepare_release  # noqa: E402


def _populate_mock_bundle(bundle_dir: Path, *, include_empty_placeholders: bool = False) -> None:
    linux_files = {
        "linux-x64/bin/ffmpeg": b"linux-ffmpeg-binary",
        "linux-x64/bin/ffprobe": b"linux-ffprobe-binary",
        "linux-x64/lib/libopus.so": b"linux-opus-lib",
        "linux-x64/lib/libsodium.so": b"linux-sodium-lib",
        "linux-x64/lib/libdave.so": b"linux-dave-lib",
        "linux-x64/LICENSE.txt": b"MIT",
    }
    windows_files = {
        "windows-x64/bin/ffmpeg.exe": b"windows-ffmpeg-binary",
        "windows-x64/bin/ffprobe.exe": b"windows-ffprobe-binary",
        "windows-x64/dll/libopus-0.x64.dll": b"windows-opus-dll",
        "windows-x64/dll/libssp-0.dll": b"windows-ssp-dll",
        "windows-x64/dll/libsodium-x64.dll": b"windows-sodium-dll",
        "windows-x64/dll/libdave-x64.dll": b"windows-dave-dll",
        "windows-x64/LICENSE.txt": b"MIT",
    }

    for rel, content in {**linux_files, **windows_files}.items():
        path = bundle_dir / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)

    os.chmod(bundle_dir / "linux-x64/bin/ffmpeg", 0o755)
    os.chmod(bundle_dir / "linux-x64/bin/ffprobe", 0o755)

    if include_empty_placeholders:
        for rel in (
            "linux-x64/bin/empty",
            "linux-x64/lib/empty",
            "windows-x64/bin/empty",
            "windows-x64/dll/empty",
        ):
            (bundle_dir / rel).write_bytes(b"")


class TestPrepareRelease(unittest.TestCase):
    def test_parse_bool(self) -> None:
        for truthy in ("1", "true", "TRUE", "yes", " on "):
            self.assertTrue(prepare_release.parse_bool(truthy))
        for falsy in ("0", "false", "False", "no", "off", "", "  "):
            self.assertFalse(prepare_release.parse_bool(falsy))
        with self.assertRaises(argparse.ArgumentTypeError):
            prepare_release.parse_bool("maybe")

    def test_parse_release_tag_valid(self) -> None:
        self.assertEqual(prepare_release.parse_release_tag("v1.6.0"), ("1.6.0", False))
        self.assertEqual(prepare_release.parse_release_tag("v0.0.1"), ("0.0.1", False))
        self.assertEqual(prepare_release.parse_release_tag("v1.7.0-rc.1"), ("1.7.0-rc.1", True))
        self.assertEqual(prepare_release.parse_release_tag("v2.0.0-beta1"), ("2.0.0-beta1", True))
        self.assertEqual(prepare_release.parse_release_tag(" v0.1.2-alpha.3 "), ("0.1.2-alpha.3", True))
        self.assertEqual(prepare_release.parse_release_tag("v1.2.3-0a"), ("1.2.3-0a", True))

    def test_parse_release_tag_invalid(self) -> None:
        for bad in (
            "master",
            "1.6.0",
            "v1.6",
            "v01.2.3",
            "v1.2.3-01",
            "v1.7.0-.1",
            "v1.7.0-rc.",
            "v1.7.0-rc..1",
            "v1.6.0+build1",
            "v1.6.0+bad space",
            "v1.6.0-",
        ):
            with self.subTest(tag=bad):
                with self.assertRaises(ValueError):
                    prepare_release.parse_release_tag(bad)

    def test_patch_package_lua(self) -> None:
        source = 'return {\r\n  version = "REPLACE_ME",\r\n  name = "filispeen/discord.lua",\r\n}\r\n'
        patched = prepare_release.patch_package_lua(source, "1.6.1")
        self.assertIn('version = "1.6.1"', patched)
        self.assertIn("\r\n", patched)

        with self.assertRaises(ValueError):
            prepare_release.patch_package_lua('return { version = "1.0.0" }\n', "1.6.1")

        duplicated = 'version = "REPLACE_ME"\nversion = "REPLACE_ME"\n'
        with self.assertRaises(ValueError):
            prepare_release.patch_package_lua(duplicated, "1.6.1")

        for bad_version in ("", '1.0"', "1.0\\2", "1.0\n2", "1.0\r2"):
            with self.subTest(version=bad_version):
                with self.assertRaises(ValueError):
                    prepare_release.patch_package_lua('version = "REPLACE_ME"\n', bad_version)

    def test_validate_bundle_dir_rejects_missing_or_partial(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaises(FileNotFoundError):
                prepare_release.validate_bundle_dir(root / "missing")

            bundle = root / "bundle"
            _populate_mock_bundle(bundle)
            (bundle / "linux-x64/lib/libdave.so").unlink()
            with self.assertRaises(ValueError):
                prepare_release.validate_bundle_dir(bundle)

            _populate_mock_bundle(bundle)
            (bundle / "windows-x64/dll/libssp-0.dll").write_bytes(b"")
            with self.assertRaises(ValueError):
                prepare_release.validate_bundle_dir(bundle)

    def test_read_tag_message_errors_on_missing_explicit_file(self) -> None:
        self.assertEqual(prepare_release.read_tag_message(None), "")
        with tempfile.TemporaryDirectory() as tmp:
            missing = Path(tmp) / "does-not-exist.md"
            with self.assertRaises(FileNotFoundError):
                prepare_release.read_tag_message(missing)

    def test_end_to_end_prepare_release_and_excludes_empty_placeholders(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bundle_dir = root / "lib" / "bundle"
            _populate_mock_bundle(bundle_dir, include_empty_placeholders=True)

            # Add a Linux symlink to verify symlink preservation.
            link_path = bundle_dir / "linux-x64/lib/libopus.so.0"
            link_path.symlink_to("libopus.so")

            package_lua = root / "package.lua"
            package_lua.write_text('return {\r\n  version = "REPLACE_ME",\r\n}\r\n', encoding="utf-8", newline="")

            bundle_sha = root / "bundle.sha256"
            out_dir = root / "release-out"
            tag_msg = root / "tag-msg.md"
            tag_msg.write_text("Added voice stability improvements.\n", encoding="utf-8")
            gh_out = root / "github_output.txt"

            outputs = prepare_release.prepare_release(
                tag="v1.7.0",
                bundle_dir=bundle_dir,
                package_lua=package_lua,
                bundle_sha_out=bundle_sha,
                out_dir=out_dir,
                tag_message_file=tag_msg,
                prerelease=False,
                patch_package=True,
                github_output=gh_out,
            )

            self.assertEqual(outputs["tag"], "v1.7.0")
            self.assertEqual(outputs["clean_version"], "1.7.0")
            self.assertEqual(outputs["prerelease"], "false")

            linux_archive = out_dir / "discord-bundle-linux-x64.tar.xz"
            windows_archive = out_dir / "discord-bundle-windows-x64.zip"
            self.assertTrue(linux_archive.is_file())
            self.assertTrue(windows_archive.is_file())

            with tarfile.open(linux_archive, "r:xz") as tf:
                names = tf.getnames()
                self.assertIn("linux-x64/bin/ffmpeg", names)
                self.assertIn("linux-x64/lib/libopus.so.0", names)
                self.assertNotIn("linux-x64/bin/empty", names)
                self.assertNotIn("linux-x64/lib/empty", names)
                ffmpeg_info = tf.getmember("linux-x64/bin/ffmpeg")
                self.assertTrue(ffmpeg_info.mode & stat.S_IXUSR)
                self.assertTrue(tf.getmember("linux-x64/lib/libopus.so.0").issym())

            with zipfile.ZipFile(windows_archive, "r") as zf:
                names = zf.namelist()
                self.assertIn("windows-x64/bin/ffmpeg.exe", names)
                self.assertIn("windows-x64/dll/libsodium-x64.dll", names)
                self.assertNotIn("windows-x64/bin/empty", names)
                self.assertNotIn("windows-x64/dll/empty", names)

            actual_linux_sha = hashlib.sha256(linux_archive.read_bytes()).hexdigest()
            actual_win_sha = hashlib.sha256(windows_archive.read_bytes()).hexdigest()
            self.assertEqual(outputs["linux_sha256"], actual_linux_sha)
            self.assertEqual(outputs["windows_sha256"], actual_win_sha)

            sha_text = bundle_sha.read_text(encoding="utf-8")
            self.assertEqual(sha_text, (out_dir / "bundle.sha256").read_text(encoding="utf-8"))
            self.assertRegex(sha_text, rf"^Linux={actual_linux_sha}\nWindows={actual_win_sha}\n$")

            patched_pkg = package_lua.read_bytes().decode("utf-8")
            self.assertIn('version = "1.7.0"', patched_pkg)
            self.assertIn("\r\n", patched_pkg)

            body = (out_dir / "release-body.md").read_text(encoding="utf-8")
            self.assertIn("Added voice stability improvements.", body)
            self.assertIn("lit install filispeen/discord.lua@1.7.0", body)
            self.assertIn(actual_linux_sha, body)
            self.assertIn(actual_win_sha, body)

            gh_out_lines = gh_out.read_text(encoding="utf-8").splitlines()
            expected_lines = [
                "tag=v1.7.0",
                "clean_version=1.7.0",
                "prerelease=false",
                "linux_archive=discord-bundle-linux-x64.tar.xz",
                "windows_archive=discord-bundle-windows-x64.zip",
                "checksum_file=bundle.sha256",
                f"linux_sha256={actual_linux_sha}",
                f"windows_sha256={actual_win_sha}",
            ]
            self.assertEqual(gh_out_lines, expected_lines)

    def test_windows_zip_is_deterministic_and_rejects_broken_symlink(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bundle_dir = root / "bundle"
            _populate_mock_bundle(bundle_dir)

            zip_a = root / "a.zip"
            zip_b = root / "b.zip"
            prepare_release.create_windows_archive(bundle_dir, zip_a)
            target = bundle_dir / "windows-x64/bin/ffmpeg.exe"
            os.utime(target, (1700000000, 1700000000))
            prepare_release.create_windows_archive(bundle_dir, zip_b)
            self.assertEqual(zip_a.read_bytes(), zip_b.read_bytes())

            (bundle_dir / "windows-x64/dll/broken.dll").symlink_to("missing-target.dll")
            with self.assertRaises(ValueError):
                prepare_release.create_windows_archive(bundle_dir, root / "c.zip")

    def test_fail_fast_does_not_mutate_bundle_sha_on_bad_package_lua(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bundle_dir = root / "bundle"
            _populate_mock_bundle(bundle_dir)
            package_lua = root / "package.lua"
            package_lua.write_text('return { version = "1.0.0" }\n', encoding="utf-8")
            bundle_sha = root / "bundle.sha256"
            bundle_sha.write_text("Linux=REPLACE_ME\nWindows=REPLACE_ME\n", encoding="utf-8")

            with self.assertRaises(ValueError):
                prepare_release.prepare_release(
                    tag="v1.7.0",
                    bundle_dir=bundle_dir,
                    package_lua=package_lua,
                    bundle_sha_out=bundle_sha,
                    out_dir=root / "out",
                    patch_package=True,
                )

            self.assertEqual(bundle_sha.read_text(encoding="utf-8"), "Linux=REPLACE_ME\nWindows=REPLACE_ME\n")
            self.assertFalse((root / "out").exists())

    def test_prerelease_and_cli_main(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bundle_dir = root / "lib" / "bundle"
            _populate_mock_bundle(bundle_dir)
            package_lua = root / "package.lua"
            package_lua.write_text('return { version = "REPLACE_ME" }\n', encoding="utf-8")
            out_dir = root / "out"

            ok_buf = io.StringIO()
            with contextlib.redirect_stdout(ok_buf):
                rc = prepare_release.main(
                    [
                        "--tag", "v1.8.0-rc.1",
                        "--bundle-dir", str(bundle_dir),
                        "--package-lua", str(package_lua),
                        "--bundle-sha-out", str(root / "bundle.sha256"),
                        "--out-dir", str(out_dir),
                        "--tag-message-file", "",
                        "--github-output", "",
                    ]
                )
            self.assertEqual(rc, 0, msg=ok_buf.getvalue())
            self.assertIn("Prepared release v1.8.0-rc.1", ok_buf.getvalue())
            self.assertIn('version = "REPLACE_ME"', package_lua.read_text(encoding="utf-8"))
            body = (out_dir / "release-body.md").read_text(encoding="utf-8")
            self.assertNotIn("lit install", body)
            discord_notes = (out_dir / "discord-changelog.md").read_text(encoding="utf-8")
            self.assertIn("Release v1.8.0-rc.1 is now available.", discord_notes)

            err_buf = io.StringIO()
            with contextlib.redirect_stdout(err_buf):
                bad_rc = prepare_release.main(["--tag", "invalid-tag"])
            self.assertEqual(bad_rc, 1)
            self.assertIn("::error::Invalid release tag", err_buf.getvalue())


if __name__ == "__main__":
    unittest.main()
