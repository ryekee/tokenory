# [INPUT]: Synthetic archives and a stand-in for the download, extraction and signing tools.
# [OUTPUT]: Checks integrity, architecture, signing order and stale resource replacement without networking.
# [POS]: Protect the version-pinned collector packaging path, independently of the user's sign-ins.
# [PROTOCOL]: Update this header on change, then check AGENTS.md
from hashlib import sha256
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import embed_subscription_helper as helper


class SubscriptionHelperTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.cache = self.root / "cache"
        self.contents = self.root / "App with spaces.app" / "Contents"
        self.tools = []
        self.payload = b"test package, never executed"
        self.version = helper.VERSION

    def run_tool(self, args, *, check):
        self.assertTrue(check)
        self.tools.append(args)
        if args[0] == "/usr/bin/curl":
            Path(args[args.index("--output") + 1]).write_bytes(self.payload)
        elif args[0] == "/usr/bin/tar":
            folder = Path(args[args.index("-C") + 1])
            (folder / "CodexBarCLI").write_bytes(b"binary")
            (folder / helper.BUNDLE).mkdir()
            (folder / helper.BUNDLE / "provider.js").write_text("test")
            (folder / "VERSION").write_text(self.version + "\n")
            (folder / "THIRD_PARTY_NOTICES").write_text("test-notice")
        elif args[0] == "/usr/bin/codesign":
            self.assertTrue(Path(args[-1]).exists())
        else:
            self.fail(f"Unexpected program {args[0]}")

    def test_pinned_download_verifies_before_caching_and_rechecks_offline(self):
        self.assertEqual(set(helper.DIGESTS), {"arm64", "x86_64"})
        self.assertEqual(len(set(helper.DIGESTS.values())), 2)
        for value in helper.DIGESTS.values():
            self.assertRegex(value, r"^[a-f0-9]{64}$")
        digest = sha256(self.payload).hexdigest()
        with patch.dict(helper.DIGESTS, {"arm64": digest}), patch.object(subprocess, "run", self.run_tool):
            path = helper.archive("arm64", self.cache)
            self.assertEqual(helper.archive("arm64", self.cache), path)
            self.assertEqual(len(self.tools), 1)
            self.assertEqual(self.tools[0][-1], f"https://github.com/steipete/CodexBar/releases/download/v{helper.VERSION}/{path.name}")
            self.assertIn("--proto-redir", self.tools[0])
            self.assertEqual(self.tools[0].count("=https"), 2)
            path.write_bytes(b"truncated")
            with self.assertRaises(ValueError):
                helper.archive("arm64", self.cache)
            self.assertEqual(len(self.tools), 1)

    def test_wrong_download_never_reaches_the_cache(self):
        with patch.object(subprocess, "run", self.run_tool), self.assertRaises(ValueError):
            helper.archive("x86_64", self.cache)
        self.assertEqual(list(self.cache.iterdir()), [])

    def test_invalid_version_or_signer_preserves_previous_build(self):
        old = self.contents / "Helpers" / "CodexBarCLI"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"old")
        self.version = "different"
        with patch.object(subprocess, "run", self.run_tool), self.assertRaises(ValueError):
            helper.embed(self.root / "package.tar.gz", self.contents)
        self.assertEqual(old.read_bytes(), b"old")

        def reject(args, *, check):
            self.run_tool(args, check=check)
            if args[0] == "/usr/bin/codesign" and args[-1].name == helper.BUNDLE:
                raise subprocess.CalledProcessError(1, args)
        self.version = helper.VERSION
        with patch.object(subprocess, "run", reject), self.assertRaises(subprocess.CalledProcessError):
            helper.embed(self.root / "package.tar.gz", self.contents)
        self.assertEqual(old.read_bytes(), b"old")

    def test_replaces_entire_bundle_and_embeds_attribution(self):
        resources = self.contents / "Helpers" / helper.BUNDLE
        resources.mkdir(parents=True)
        (resources / "retired.js").touch()
        with patch.object(subprocess, "run", self.run_tool):
            helper.embed(self.root / "package.tar.gz", self.contents)
        self.assertEqual([p.name for p in resources.iterdir()], ["provider.js"])
        self.assertEqual((resources.parent / "CodexBarCLI").read_bytes(), b"binary")
        self.assertEqual((self.contents / "Resources/CodexBar-ThirdPartyNotices.txt").read_text(), "test-notice")
        self.assertEqual((self.contents / "Resources/CodexBar-Version.txt").read_text().strip(), helper.VERSION)
        for name in ["CodexBarCLI", helper.BUNDLE]:
            sign = [args for args in self.tools if args[0] == "/usr/bin/codesign" and args[-1].name == name]
            self.assertEqual(len(sign), 2)
            self.assertIn("--verify", sign[0])
            self.assertTrue(any(helper.TEAM in arg for arg in sign[0] if isinstance(arg, str)))
            self.assertIn("--sign", sign[1])
