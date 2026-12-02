import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


HOOK = Path(__file__).resolve().parents[1] / "launch_latest.swift"
PRODUCT = "ee.ryek.tokenory"


class LaunchCleanupTests(unittest.TestCase):
    def test_only_disposable_app_bundles_are_selected(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder).resolve()
            build = base / ".build"

            def bundle(path, identifier, legacy_helper=False):
                app = build / path
                contents = app / "Contents"
                contents.mkdir(parents=True)
                info = {"CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL"}
                (contents / "Info.plist").write_bytes(plistlib.dumps(info))
                if legacy_helper:
                    (contents / "Helpers").mkdir()
                    (contents / "Helpers/tokenory").touch()
                return app

            disposable = [
                bundle("qa-instances/Copy.app", PRODUCT),
                bundle("qa-instances/New.app", PRODUCT + ".qa.layout"),
                bundle("old-qa/window/Probe.app", "ee.ryek.qa.hud.example", legacy_helper=True),
            ]
            bundle("xcode/Build/Products/Debug/Tokenory.app", PRODUCT)
            bundle("trials/Keep.app", PRODUCT + ".qa.cloud")
            bundle("releases/Keep.app", PRODUCT + ".qa.release")
            bundle("old-qa/DerivedData/Keep.app", PRODUCT + ".qa.compile")
            bundle("old-qa/Unrelated.app", "ee.ryek.local.other")
            bundle("old-qa/Regular.app", PRODUCT)
            outside = bundle(base / "outside/QA.app", PRODUCT + ".qa.outside")
            (build / "linked-folder").symlink_to(outside.parent)
            (build / "linked.app").symlink_to(outside)
            (disposable[0].parent / "ledger.sqlite").touch()

            result = subprocess.run(
                ["/usr/bin/swift", str(HOOK), str(build), "--list-qa"],
                capture_output=True, text=True, check=True,
            )
            self.assertEqual(set(result.stdout.splitlines()), {str(app) for app in disposable})

    def test_failed_handoff_keeps_previous_signed_app(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            scripts = root / "script"
            scripts.mkdir()
            entry = scripts / "build_and_run.sh"
            shutil.copy2(HOOK.with_name(entry.name), entry)

            def executable(name, body):
                path = scripts / name
                path.write_text("#!/bin/bash\nset -eu\n" + body)
                path.chmod(0o755)

            (scripts / "cloudkit_release_profile.py").write_text("print('fixture')\n")
            executable("build.sh", "exit 0")
            executable("sign_cloudkit_app.sh", 'test -z "${FAIL_SIGNING:-}"')
            (scripts / "launch_latest.swift").write_text("""
                import Foundation
                let root = URL(fileURLWithPath: CommandLine.arguments[1])
                let staged = URL(fileURLWithPath: CommandLine.arguments[2])
                let destination = root.appendingPathComponent("trials/latest/Tokenory.app")
                guard renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) == 0 else { exit(2) }
                exit(1)
            """)
            product = root / ".build/xcode/Build/Products/Release/Tokenory.app"
            latest = root / ".build/trials/latest/Tokenory.app"
            for app, build in [(product, "new"), (latest, "old")]:
                app.mkdir(parents=True)
                (app / "fixture").write_text(build)
            env = dict(os.environ, TOKENORY_CONFIGURATION="Release", FAIL_SIGNING="1")
            trials = latest.parent.parent
            outside = root / "external-trials"
            trials.rename(outside)
            trials.symlink_to(outside, target_is_directory=True)
            linked = subprocess.run([entry], env=env, text=True, capture_output=True)
            self.assertNotEqual(linked.returncode, 0)
            self.assertIn("symlinked", linked.stderr)
            self.assertEqual((latest / "fixture").read_text(), "old")
            trials.unlink()
            outside.rename(trials)

            signing = subprocess.run([entry], env=env, text=True, capture_output=True)
            self.assertNotEqual(signing.returncode, 0)
            self.assertEqual((latest / "fixture").read_text(), "old")
            self.assertEqual(list(latest.parent.parent.glob(".launch-*")), [])

            del env["FAIL_SIGNING"]
            handoff = subprocess.run([entry], env=env, text=True, capture_output=True)
            self.assertNotEqual(handoff.returncode, 0)
            self.assertIn("retained app", handoff.stderr)
            self.assertEqual((latest / "fixture").read_text(), "new")
            backups = list(latest.parent.parent.glob(".launch-*/Tokenory.app/fixture"))
            self.assertEqual([file.read_text() for file in backups], ["old"])
