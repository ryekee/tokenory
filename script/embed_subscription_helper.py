#!/usr/bin/env python3
"""Stage the pinned, signed CodexBar collector and its built-in provider resources.

The build downloads the collector. Usage queries run through the bundled copy.
"""
from hashlib import sha256
from pathlib import Path
import argparse
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = "0.88.3"
TEAM = "Y5PE65HELJ"
BUNDLE = "CodexBar_CodexBarCore.bundle"
DIGESTS = {
    "arm64": "ef59216ac0d80fe80bc740e5dcd77941000395349cf2f737c02575c9d2349897",
    "x86_64": "dccfa06bde5e2ce19e11687e754bf9d04bf0d8c624fa55d14a54cebf165836ce",
}


def verify(path: Path, arch: str) -> None:
    if sha256(path.read_bytes()).hexdigest() != DIGESTS[arch]:
        raise ValueError(f"CodexBarCLI {VERSION} ({arch}) failed SHA-256 verification")


def archive(arch: str, cache: Path) -> Path:
    name = f"CodexBarCLI-v{VERSION}-macos-{arch}.tar.gz"
    path = cache / name
    if path.exists():
        verify(path, arch)
        return path
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        download = Path(tmp) / name
        url = f"https://github.com/steipete/CodexBar/releases/download/v{VERSION}/{name}"
        subprocess.run(["/usr/bin/curl", "--proto", "=https", "--proto-redir", "=https",
                        "--fail", "--location", "--retry", "2", "--max-time", "180",
                        "--silent", "--show-error", "--output", download, url], check=True)
        verify(download, arch)
        os.replace(download, path)
    return path


def embed(path: Path, contents: Path) -> None:
    helpers, resources = contents / "Helpers", contents / "Resources"
    helpers.mkdir(parents=True, exist_ok=True)
    resources.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=helpers) as tmp:
        stage = Path(tmp)
        subprocess.run(["/usr/bin/tar", "-xzf", path, "-C", stage, "CodexBarCLI", BUNDLE,
                        "THIRD_PARTY_NOTICES", "VERSION"], check=True)
        if (stage / "VERSION").read_text().strip() != VERSION:
            raise ValueError("Unexpected CodexBarCLI version")
        for name in ("CodexBarCLI", BUNDLE):
            source = stage / name
            subprocess.run(["/usr/bin/codesign", "--verify", "--strict",
                            f'-R=anchor apple generic and certificate leaf[subject.OU] = "{TEAM}"',
                            source], check=True)
            subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", source], check=True)
        # Replace the complete resource set so a removed provider cannot survive an upgrade.
        if (helpers / BUNDLE).exists():
            os.replace(helpers / BUNDLE, stage / "previous.bundle")
        for name in ("CodexBarCLI", BUNDLE):
            os.replace(stage / name, helpers / name)
        shutil.copyfile(stage / "THIRD_PARTY_NOTICES", resources / "CodexBar-ThirdPartyNotices.txt")
        shutil.copyfile(stage / "VERSION", resources / "CodexBar-Version.txt")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=DIGESTS, default=os.uname().machine)
    parser.add_argument("--contents", type=Path, help="Built Tokenory.app/Contents. Omit to cache only.")
    args = parser.parse_args()
    package = archive(args.arch, ROOT / ".build" / "subscriptions")
    if args.contents:
        if args.contents.name != "Contents" or args.contents.parent.suffix != ".app":
            parser.error("--contents must name an app bundle's Contents directory")
        embed(package, args.contents)
