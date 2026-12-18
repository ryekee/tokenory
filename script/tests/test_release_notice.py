"""Release guard for the local update notice and its appearance-aware icon strips."""
import json
from pathlib import Path
import plistlib
import shutil
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import check_update_notice as notice


class ReleaseNoticeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.resources = self.root / "Tokenory/Resources"
        self.assets = self.resources / "Assets.xcassets"
        self.source = self.resources / "UpdateNotice.json"
        self.app = self.root / "Example.app"
        self.bundle = self.app / "Contents/Resources"
        self.bundle.mkdir(parents=True)
        (self.root / "project.yml").write_text("  MARKETING_VERSION: '1.2.3'\n  CURRENT_PROJECT_VERSION: '12'\n")
        self.info = self.app / "Contents/Info.plist"
        self.info.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "12"}))
        for prefix in ("Duo-", "Motion-Duo-"):
            name = prefix + "gauge.imageset"
            shutil.copytree(notice.MACOS / "Tokenory/Resources/Assets.xcassets" / name, self.assets / name)
        self.item = {"icon": "gauge", "category": "improved",
                     "en": {"title": "Speed", "body": "See live speed."},
                     "zh-Hans": {"title": "速度", "body": "查看实时速度。"}}
        self.payload = {"version": "1.2.3", "build": 12, "items": [self.item]}
        self.source.write_text(json.dumps(self.payload))
        shutil.copy(self.source, self.bundle)

    def test_bundled_notice_must_match_source_and_app(self):
        notice.check(self.root, self.app)
        bundled = self.bundle / self.source.name
        bundled.write_text("{}")
        with self.assertRaisesRegex(ValueError, "differs from source"):
            notice.check(self.root, self.app)
        shutil.copy(self.source, self.bundle)
        self.info.write_bytes(plistlib.dumps({"CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "11"}))
        with self.assertRaisesRegex(ValueError, "version differs"):
            notice.check(self.root, self.app)

    def test_rejects_stale_content_and_duplicate_or_unsorted_rows(self):
        for data in ({"version": "1.2.2"}, {"build": 11}, {"items": []},
                     {"items": [dict(self.item, category="other")]},
                     {"items": [dict(self.item, en={"title": "Speed", "body": " "})]},
                     {"items": [self.item, self.item]},
                     {"items": [self.item, dict(self.item, icon="other")]},
                     {"items": [self.item, dict(self.item, category="new", icon="other")]}):
            with self.subTest(data=data), self.assertRaises(ValueError):
                notice.validate({**self.payload, **data}, "1.2.3", 12, self.assets)

    def test_rejects_missing_or_single_frame_motion_asset(self):
        motion = self.assets / "Motion-Duo-gauge.imageset/dark@2x.png"
        motion.unlink()
        with self.assertRaises(FileNotFoundError):
            notice.check(self.root)
        shutil.copy(self.assets / "Duo-gauge.imageset/dark@2x.png", motion)
        with self.assertRaisesRegex(ValueError, "20 square frame"):
            notice.check(self.root)
