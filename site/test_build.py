"""Exercise website download selection offline against GitHub release metadata."""
import json
import unittest
from unittest.mock import patch

import build


def asset(name, state="uploaded"):
    return {"name": name, "state": state}


class MacDownloadTests(unittest.TestCase):
    def test_refresh_keeps_the_dmg_for_manual_download(self):
        dmg = "Tokenory-1.2.3-macOS-arm64.dmg"
        release = {
            "tag_name": "v1.2.3", "draft": False, "prerelease": False,
            "published_at": "2026-12-01T00:00:00Z", "body": "", "body_html": "",
            "assets": [asset(dmg), asset("Tokenory-1.2.3-macOS-arm64.zip")],
        }
        with patch.object(build.subprocess, "check_output", side_effect=["[]", json.dumps(release)]), \
                patch.object(build, "METADATA") as metadata:
            build.refresh_releases("v1.2.3")
        latest = json.loads(metadata.write_text.call_args.args[0])[0]
        self.assertEqual(build.download(latest), f"{build.REPO}/releases/download/v1.2.3/{dmg}")

    def test_highest_build_wins_before_format(self):
        zip_name = "Tokenory-1.2.3-build10-macOS-arm64.zip"
        dmg = "Tokenory-1.2.3-build10-macOS-arm64.dmg"
        files = [asset("Tokenory-1.2.3-build9-macOS-arm64.dmg"), asset(zip_name)]
        self.assertEqual(build.mac_archive("v1.2.3", files), zip_name)
        self.assertEqual(build.mac_archive("v1.2.3", files + [asset(dmg)]), dmg)

    def test_legacy_zip_ignores_incomplete_or_unrelated_installers(self):
        name = "Tokenory-1.2.3-macOS-arm64.zip"
        files = [asset("Tokenory-1.2.3-macOS-arm64.dmg", "new"),
                 asset("Tokenory-1.2.4-macOS-arm64.dmg"), asset("SHA256SUMS.txt")]
        self.assertIsNone(build.mac_archive("v1.2.3", files))
        self.assertEqual(build.mac_archive("v1.2.3", files + [asset(name)]), name)
        self.assertEqual(build.download({"tag": "v1.2.3"}), f"{build.REPO}/releases/download/v1.2.3/{name}")


if __name__ == "__main__":
    unittest.main()
