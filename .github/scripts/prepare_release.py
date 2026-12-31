#!/usr/bin/env python3
"""Prepare discord.lua release archives, checksums, package metadata, and changelogs.

Uses only the Python 3 standard library.
"""

from __future__ import annotations

import argparse
import hashlib
import re
import subprocess
import sys
import zipfile
from pathlib import Path
from typing import Dict, List, Optional, Tuple


_TAG_RE = re.compile(
    r"^v((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)"
    r"(?:-(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)"
    r"(?:\.(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*)?)$"
)
_PLACEHOLDER_VERSION_RE = re.compile(r'(version\s*=\s*")REPLACE_ME(")')
_LINUX_ARCHIVE = "discord-bundle-linux-x64.tar.xz"
_WINDOWS_ARCHIVE = "discord-bundle-windows-x64.zip"
_CHECKSUM_FILE = "bundle.sha256"
_FIXED_ZIP_TIME = (1980, 1, 1, 0, 0, 0)

_REQUIRED_LINUX_FILES = (
    "bin/ffmpeg",
    "bin/ffprobe",
    "lib/libopus.so",
    "lib/libsodium.so",
    "lib/libdave.so",
)
_REQUIRED_WINDOWS_FILES = (
    "bin/ffmpeg.exe",
    "bin/ffprobe.exe",
    "dll/libopus-0.x64.dll",
    "dll/libssp-0.dll",
    "dll/libsodium-x64.dll",
    "dll/libdave-x64.dll",
)
_LINUX_EXCLUDED_PLACEHOLDERS = ("linux-x64/bin/empty", "linux-x64/lib/empty")
_WINDOWS_EXCLUDED_PLACEHOLDERS = {"windows-x64/bin/empty", "windows-x64/dll/empty"}


def parse_bool(value: str) -> bool:
    normalized = value.strip().lower()
    if normalized in ("1", "true", "yes", "on"):
        return True
    if normalized in ("0", "false", "no", "off", ""):
        return False
    raise argparse.ArgumentTypeError(f"Invalid boolean value: {value!r}")


def _parse_optional_path(value: str) -> Optional[Path]:
    cleaned = value.strip()
    return Path(cleaned) if cleaned else None


def parse_release_tag(tag: str) -> Tuple[str, bool]:
    """Validate a strict SemVer release tag (without +build) and return (clean_version, is_prerelease)."""
    cleaned = tag.strip()
    match = _TAG_RE.match(cleaned)
    if not match:
        raise ValueError(
            f"Invalid release tag {tag!r}; expected SemVer format vX.Y.Z or vX.Y.Z-<prerelease>."
        )
    version = match.group(1)
    is_prerelease = "-" in version
    return version, is_prerelease


def patch_package_lua(text: str, version: str) -> str:
    """Replace the single `version = \"REPLACE_ME\"` placeholder in package.lua."""
    if not version or any(ch in version for ch in ('"', "\\", "\n", "\r")):
        raise ValueError(f"Invalid version for package.lua: {version!r}")

    matches = list(_PLACEHOLDER_VERSION_RE.finditer(text))
    if len(matches) != 1:
        raise ValueError(
            f"Expected exactly 1 'version = \"REPLACE_ME\"' entry in package.lua, found {len(matches)}."
        )
    return _PLACEHOLDER_VERSION_RE.sub(rf"\g<1>{version}\g<2>", text, count=1)


def _missing_artifacts(base_dir: Path, required: Tuple[str, ...]) -> List[str]:
    missing: List[str] = []
    for rel in required:
        path = base_dir / rel
        if not path.is_file() or path.stat().st_size == 0:
            missing.append(rel)
    return missing


def validate_bundle_dir(bundle_dir: Path) -> Tuple[Path, Path]:
    """Verify Linux and Windows bundle directories contain all required built artifacts."""
    linux_dir = bundle_dir / "linux-x64"
    windows_dir = bundle_dir / "windows-x64"

    if not linux_dir.is_dir():
        raise FileNotFoundError(f"Missing Linux bundle directory: {linux_dir}")
    if not windows_dir.is_dir():
        raise FileNotFoundError(f"Missing Windows bundle directory: {windows_dir}")

    missing_linux = _missing_artifacts(linux_dir, _REQUIRED_LINUX_FILES)
    if missing_linux:
        raise ValueError(
            f"Linux bundle directory is missing required non-empty artifacts ({', '.join(missing_linux)}): {linux_dir}"
        )

    missing_windows = _missing_artifacts(windows_dir, _REQUIRED_WINDOWS_FILES)
    if missing_windows:
        raise ValueError(
            f"Windows bundle directory is missing required non-empty artifacts ({', '.join(missing_windows)}): {windows_dir}"
        )

    return linux_dir, windows_dir


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def create_linux_archive(bundle_dir: Path, archive_path: Path) -> None:
    """Create a .tar.xz archive rooted at `linux-x64`, preserving modes and symlinks."""
    archive_path.unlink(missing_ok=True)
    cmd = ["tar", "-C", str(bundle_dir)]
    for pattern in _LINUX_EXCLUDED_PLACEHOLDERS:
        cmd.append(f"--exclude={pattern}")
    cmd.extend(["-cJf", str(archive_path.resolve()), "linux-x64"])
    subprocess.run(cmd, check=True)


def create_windows_archive(bundle_dir: Path, archive_path: Path) -> None:
    """Create a deterministic .zip archive rooted at `windows-x64`."""
    archive_path.unlink(missing_ok=True)
    windows_dir = bundle_dir / "windows-x64"
    entries: List[Tuple[str, Path]] = []

    for path in windows_dir.rglob("*"):
        arcname = path.relative_to(bundle_dir).as_posix()
        if arcname in _WINDOWS_EXCLUDED_PLACEHOLDERS:
            continue
        if path.is_symlink() and not path.exists():
            raise ValueError(f"Broken symlink in Windows bundle: {path}")
        if path.is_file():
            entries.append((arcname, path))

    entries.sort(key=lambda item: item[0])

    with zipfile.ZipFile(archive_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for arcname, path in entries:
            info = zipfile.ZipInfo(filename=arcname, date_time=_FIXED_ZIP_TIME)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = (path.stat().st_mode & 0xFFFF) << 16
            zf.writestr(info, path.read_bytes())


def read_tag_message(path: Optional[Path]) -> str:
    if path is None:
        return ""
    if not path.is_file():
        raise FileNotFoundError(f"Tag message file not found: {path}")
    return path.read_text(encoding="utf-8", errors="replace").strip()


def build_release_notes(
    tag: str,
    version: str,
    is_prerelease: bool,
    tag_message: str,
    linux_sha256: str,
    windows_sha256: str,
) -> Tuple[str, str]:
    """Return (github_release_body_md, discord_changelog_md)."""
    sections: List[str] = []
    discord_sections: List[str] = []

    if tag_message:
        sections.append(tag_message)
        discord_sections.append(tag_message)
    else:
        discord_sections.append(f"Release {tag} is now available.")

    if not is_prerelease:
        install_block = (
            "### Installation\n\n"
            "```bash\n"
            f"lit install filispeen/discord.lua@{version}\n"
            "```"
        )
        sections.append(install_block)

    checksum_table = (
        "### Native Bundle SHA-256 Checksums\n\n"
        "| Asset | SHA-256 |\n"
        "| :--- | :--- |\n"
        f"| `{_LINUX_ARCHIVE}` | `{linux_sha256}` |\n"
        f"| `{_WINDOWS_ARCHIVE}` | `{windows_sha256}` |"
    )
    sections.append(checksum_table)

    release_body = "\n\n".join(sections).strip() + "\n"
    discord_changelog = "\n\n".join(discord_sections).strip()
    return release_body, discord_changelog


def write_github_outputs(output_path: Path, values: Dict[str, str]) -> None:
    lines: List[str] = []
    for key, val in values.items():
        if "\n" in val or "\r" in val:
            raise ValueError(f"Output value for {key!r} must be single-line.")
        lines.append(f"{key}={val}")
    with output_path.open("a", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")


def prepare_release(
    *,
    tag: str,
    bundle_dir: Path,
    package_lua: Path,
    bundle_sha_out: Path,
    out_dir: Path,
    tag_message_file: Optional[Path] = None,
    prerelease: bool = False,
    patch_package: bool = False,
    github_output: Optional[Path] = None,
) -> Dict[str, str]:
    clean_tag = tag.strip()
    clean_version, tag_is_prerelease = parse_release_tag(clean_tag)
    is_prerelease = prerelease or tag_is_prerelease

    # Fail fast on missing/invalid inputs before building archives or mutating any files.
    validate_bundle_dir(bundle_dir)
    tag_message = read_tag_message(tag_message_file)
    updated_package_lua: Optional[str] = None
    if patch_package:
        with package_lua.open("r", encoding="utf-8", newline="") as fh:
            updated_package_lua = patch_package_lua(fh.read(), clean_version)

    out_dir.mkdir(parents=True, exist_ok=True)
    linux_archive_path = out_dir / _LINUX_ARCHIVE
    windows_archive_path = out_dir / _WINDOWS_ARCHIVE

    create_linux_archive(bundle_dir, linux_archive_path)
    create_windows_archive(bundle_dir, windows_archive_path)

    linux_sha = sha256_file(linux_archive_path)
    windows_sha = sha256_file(windows_archive_path)

    checksum_content = f"Linux={linux_sha}\nWindows={windows_sha}\n"
    (out_dir / _CHECKSUM_FILE).write_text(checksum_content, encoding="utf-8", newline="\n")
    bundle_sha_out.parent.mkdir(parents=True, exist_ok=True)
    bundle_sha_out.write_text(checksum_content, encoding="utf-8", newline="\n")

    if updated_package_lua is not None:
        with package_lua.open("w", encoding="utf-8", newline="") as fh:
            fh.write(updated_package_lua)

    release_body, discord_changelog = build_release_notes(
        tag=clean_tag,
        version=clean_version,
        is_prerelease=is_prerelease,
        tag_message=tag_message,
        linux_sha256=linux_sha,
        windows_sha256=windows_sha,
    )
    (out_dir / "release-body.md").write_text(release_body, encoding="utf-8", newline="\n")
    (out_dir / "discord-changelog.md").write_text(discord_changelog + "\n", encoding="utf-8", newline="\n")

    outputs = {
        "tag": clean_tag,
        "clean_version": clean_version,
        "prerelease": "true" if is_prerelease else "false",
        "linux_archive": _LINUX_ARCHIVE,
        "windows_archive": _WINDOWS_ARCHIVE,
        "checksum_file": _CHECKSUM_FILE,
        "linux_sha256": linux_sha,
        "windows_sha256": windows_sha,
    }
    if github_output is not None:
        write_github_outputs(github_output, outputs)

    return outputs


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Prepare discord.lua release artifacts and metadata.")
    parser.add_argument("--tag", required=True, help="Release git tag (e.g. v1.6.0 or v1.7.0-rc.1)")
    parser.add_argument("--bundle-dir", type=Path, default=Path("lib/bundle"))
    parser.add_argument("--package-lua", type=Path, default=Path("package.lua"))
    parser.add_argument("--bundle-sha-out", type=Path, default=Path("bundle.sha256"))
    parser.add_argument("--tag-message-file", type=_parse_optional_path, default=None)
    parser.add_argument("--out-dir", type=Path, default=Path("release-out"))
    parser.add_argument("--prerelease", type=parse_bool, default=False)
    parser.add_argument("--patch-package-lua", action="store_true")
    parser.add_argument("--github-output", type=_parse_optional_path, default=None)
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        outputs = prepare_release(
            tag=args.tag,
            bundle_dir=args.bundle_dir,
            package_lua=args.package_lua,
            bundle_sha_out=args.bundle_sha_out,
            out_dir=args.out_dir,
            tag_message_file=args.tag_message_file,
            prerelease=args.prerelease,
            patch_package=args.patch_package_lua,
            github_output=args.github_output,
        )
    except Exception as exc:
        print(f"::error::{exc}")
        return 1

    print(
        f"Prepared release {outputs['tag']} "
        f"(prerelease={outputs['prerelease']}, "
        f"linux={outputs['linux_sha256'][:12]}..., "
        f"windows={outputs['windows_sha256'][:12]}...)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
