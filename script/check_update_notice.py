"""Check the bundled bilingual update notice and its Kubai assets before release."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import struct

MACOS = Path(__file__).resolve().parents[1] / "macos"
CATEGORIES = ("new", "improved", "fixed")


def check_icon(assets, icon):
    for prefix, frames in (("Duo-", 1), ("Motion-Duo-", 20)):
        folder = assets / f"{prefix}{icon}.imageset"
        images = json.loads((folder / "Contents.json").read_text(encoding="utf-8"))["images"]
        for dark in (False, True):
            name = ("dark" if dark else "light") + "@2x.png"
            if not any(image.get("filename") == name and image.get("scale") == "2x"
                       and any(a.get("value") == "dark" for a in image.get("appearances", [])) == dark
                       for image in images):
                raise ValueError(f"{folder.name} does not declare {name}")
            with (folder / name).open("rb") as png:
                header = png.read(24)
            if len(header) != 24 or not header.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError(f"Invalid PNG in {folder.name}/{name}")
            width, height = struct.unpack(">II", header[16:24])
            if height == 0 or width != frames * height:
                raise ValueError(f"{folder.name}/{name} must contain {frames} square frame(s)")


def validate(notice, version, build, assets):
    if (notice.get("version") != version or type(notice.get("build")) is not int
            or notice["build"] != build):
        raise ValueError(f"UpdateNotice.json must match version {version} build {build}")
    items = notice.get("items")
    if not isinstance(items, list) or not items:
        raise ValueError("Expected at least one update item")
    icons = set()
    titles = {"zh-Hans": set(), "en": set()}
    previous = 0
    for number, item in enumerate(items, 1):
        category = item.get("category")
        if category not in CATEGORIES or CATEGORIES.index(category) < previous:
            raise ValueError(f"Item {number} must follow new, improved, fixed order")
        previous = CATEGORIES.index(category)
        icon = item.get("icon")
        if not isinstance(icon, str) or not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", icon) or icon in icons:
            raise ValueError(f"Missing, duplicate or invalid icon on item {number}")
        icons.add(icon)
        for language, seen in titles.items():
            for key in ("title", "body"):
                value = item.get(language, {}).get(key)
                if not isinstance(value, str) or not value.strip() or len(value.splitlines()) != 1:
                    raise ValueError(f"Item {number} needs a single line for {language}/{key}")
            title = item[language]["title"].strip().casefold()
            if title in seen:
                raise ValueError(f"Duplicate {language} title on item {number}")
            seen.add(title)
        check_icon(assets, icon)


def check(macos, app=None):
    resources = macos / "Tokenory/Resources"
    source = (resources / "UpdateNotice.json").read_bytes()
    config = (macos / "project.yml").read_text(encoding="utf-8")

    def setting(key):
        match = re.search(rf"^ +{key}: +['\"]?([0-9.]+)['\"]? *$", config, re.MULTILINE)
        if not match:
            raise ValueError(f"Missing {key} in project.yml")
        return match[1]

    version, build = setting("MARKETING_VERSION"), setting("CURRENT_PROJECT_VERSION")
    validate(json.loads(source), version, int(build), resources / "Assets.xcassets")
    if app:
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (version, build):
            raise ValueError("Built app version differs from project.yml")
        if (app / "Contents/Resources/UpdateNotice.json").read_bytes() != source:
            raise ValueError("Built update notice differs from source")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path)
    try:
        check(MACOS, parser.parse_args().app)
    except (OSError, KeyError, ValueError, AttributeError, TypeError) as error:
        raise SystemExit(f"Update notice check failed: {error}") from error
