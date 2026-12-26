# [INPUT]: Synthetic reviewed mappings, official prices and a disposable updates checkout.
# [OUTPUT]: Verify scoped targets, independent revisions, dry runs and safe partial publication.
# [POS]: Offline contract tests for the model alias channel.
import contextlib
import datetime as dt
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import sync_pricing as sync


class PricingAliasesTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source = self.root / "reviewed.json"
        self.public = self.root / sync.ALIAS_FILE
        self.now = dt.datetime(2026, 12, 26, tzinfo=dt.timezone.utc)
        self.providers = {k: (s, p) for k, (_, s, _, p) in sync.VENDORS.items()}
        self.row = dict(client="antigravity", provider="google",
                        model="gemini-4-helium", target="gemini-helium")
        self.data = dict(schemaVersion=1, revision=1, effectiveAt="2026-12-25T00:00:00Z",
                         entries=[self.row])
        self.rate = dict(provider="google", model="gemini-helium", source=sync.GOOGLE_URL,
                         standard=dict(input=1.5, output=7.5, cacheRead=0.075))
        self.standard = dict(self.data, entries=[self.rate], revision=6)
        self.tiers = dict(self.data, schemaVersion=2, entries=[
            dict(self.rate, model="gemini-tier", longContext=self.rate["standard"], longContextFrom=200001)])
        for name, item in zip(("pricing.json", "pricing-tiers.json"), (self.standard, self.tiers)):
            (self.root / name).write_text(json.dumps(item))

    def plan(self, **updates):
        self.source.write_text(json.dumps(dict(self.data, **updates)))
        return sync.plan_aliases(self.source, self.public, [self.standard, self.tiers],
                                 self.providers, self.now)

    def test_same_log_id_can_resolve_per_client_across_both_price_channels(self):
        entries = [self.row, dict(self.row, client="antigravity-cli", target="gemini-tier")]
        body = self.plan(entries=entries)
        self.assertEqual(body, self.source.read_bytes())
        self.public.write_bytes(body)
        self.assertIsNone(self.plan(entries=entries))
        self.assertEqual(json.loads(self.plan(revision=2, entries=[]))["entries"], [])
        self.assertEqual(self.public.read_bytes(), body)

    def test_same_tool_specific_id_is_scoped_to_its_provider(self):
        rows = []
        for provider, (source, prefix) in self.providers.items():
            target = prefix + "test"
            self.standard["entries"].append(dict(self.rate, provider=provider, model=target, source=source))
            rows.append(dict(client="opencode", provider=provider, model="tool-default", target=target))
        self.assertEqual(json.loads(self.plan(entries=rows))["entries"], rows)

    def test_rejects_modified_or_stale_revisions_and_invalid_envelopes(self):
        self.public.write_bytes(self.plan(revision=3))
        for changes in [dict(revision=3, entries=[]), dict(revision=2), dict(revision=0),
                        dict(revision=True), dict(revision=2**63), dict(schemaVersion=True),
                        dict(schemaVersion=2), dict(entries=None), dict(source="other"),
                        dict(effectiveAt="2026-12-21T00:00:00+01:60"),
                        dict(effectiveAt="2026-12-21"), dict(effectiveAt="2026-12-27T00:00:00Z")]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.plan(**changes)
        self.assertEqual(json.loads(self.public.read_bytes())["revision"], 3)

    def test_rechecks_target_even_if_the_alias_revision_is_unchanged(self):
        self.public.write_bytes(self.plan())
        self.standard["effectiveAt"] = "2026-12-27T00:00:00Z"
        with self.assertRaisesRegex(ValueError, "no official price"):
            self.plan()
        self.standard["entries"] = []
        with self.assertRaisesRegex(ValueError, "no official price"):
            self.plan()
        self.assertEqual(json.loads(self.public.read_bytes()), self.data)

    def test_rejects_unknown_ids_providers_fields_collisions_and_unverified_targets(self):
        for change in [dict(model="*"), dict(model="google/foo"), dict(model="CLAUDE"),
                       dict(model="x" * 121), dict(model="unknown"), dict(model="compactor"),
                       dict(model="codex-auto-review"), dict(client="fake-tool"), dict(client="*"),
                       dict(provider="reseller"), dict(target="gemini-missing"), dict(target="claude-a"),
                       dict(model="gpt-test"), dict(model="o3-mini"), dict(model="deepseek-test"),
                       dict(model="gemini-tier"), dict(target=None), dict(standard={"input": 1})]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.plan(entries=[dict(self.row, **change)])
        self.rate["source"] = sync.OPENAI_URL
        with self.assertRaisesRegex(ValueError, "no official price"):
            self.plan()

    def test_rejects_duplicates_chains_and_cycles(self):
        for entries in [[self.row, self.row], [self.row, dict(self.row, target="gemini-tier")],
                        [dict(self.row, target=self.row["model"])],
                        [self.row, dict(self.row, model="gemini-helium", target="gemini-tier")],
                        [self.row, dict(self.row, model="gemini-helium", target=self.row["model"])]]:
            with self.subTest(entries=entries), self.assertRaisesRegex(ValueError, "duplicate|chain|cycle"):
                self.plan(entries=entries)

    def test_rejects_malformed_json_and_symlinks_without_overwriting_the_target(self):
        self.public.write_text('{"revision":1,"revision":2}')
        with self.assertRaisesRegex(ValueError, "duplicate JSON field"):
            self.plan()
        self.public.write_bytes(b" " * (1024 * 1024 + 1))
        with self.assertRaisesRegex(ValueError, "oversized"):
            self.plan()
        self.public.unlink()
        self.public.symlink_to(self.root / "absent")
        with self.assertRaisesRegex(ValueError, "symlink"):
            self.plan()
        self.assertFalse(self.public.exists())

    def test_later_official_price_does_not_block_unrelated_alias_additions(self):
        self.public.write_bytes(self.plan())
        self.standard["entries"].append(dict(self.rate, model=self.row["model"]))
        self.assertIsNotNone(self.plan(revision=2, entries=[self.row, dict(self.row, model="second")]))
        with self.assertRaisesRegex(ValueError, "conflicts"):
            self.plan(revision=2, entries=[dict(self.row, target="gemini-tier")])

    def sync(self, *args, catalog_available=True):
        rate = dict(self.rate, model="gemini-new")
        catalog = {"google": {"models": {r["model"]: dict(id=r["model"], cost=dict(
            input=1.5, output=7.5, cache_read=0.075)) for r in (self.rate, rate)}}}

        def fetch(url):
            if url == sync.REFERENCE and not catalog_available:
                raise OSError("offline")
            return json.dumps(catalog)

        entries = {r["model"]: r for r in (self.rate, rate, *self.tiers["entries"])}
        catalog["google"]["models"]["gemini-tier"] = dict(id="gemini-tier", cost=dict(
            input=1.5, output=7.5, cache_read=0.075, tiers=[dict(
                input=1.5, output=7.5, cache_read=0.075, tier=dict(type="context", size=200000))]))
        vendor = ("fixture", sync.GOOGLE_URL, lambda _: (entries, {}), "gemini-")
        with patch.object(sync, "VENDORS", {"google": vendor}), patch.object(sync, "fetch", fetch), \
                patch.object(sync, "ALIAS_SOURCE", self.source), \
                patch.object(sys, "argv", ["sync_pricing.py", str(self.root), *args]), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return sync.main()

    def test_new_official_target_and_alias_ship_together_after_a_dry_run(self):
        self.source.write_text(json.dumps(dict(self.data, entries=[dict(self.row, target="gemini-new")])))
        self.assertEqual(self.sync(), 0)
        self.assertFalse(self.public.exists())
        self.assertEqual(sync.read_feeds(self.root)[1], self.standard)
        self.assertEqual(self.sync("--write"), 0)
        self.assertEqual(self.public.read_bytes(), self.source.read_bytes())
        self.assertEqual(sync.read_feeds(self.root)[1]["revision"], 7)
        self.assertEqual(sync.read_feeds(self.root)[2], self.tiers)

    def test_alias_failure_leaves_old_mapping_and_allows_independent_price_update(self):
        self.public.write_bytes(self.plan())
        self.source.write_text(json.dumps(dict(self.data, revision=2, entries=[dict(self.row, target="gemini-unknown")])))
        self.assertEqual(self.sync("--write"), 3)
        self.assertEqual(json.loads(self.public.read_bytes()), self.data)
        self.assertEqual(sync.read_feeds(self.root)[1]["revision"], 7)

    def test_comparison_outage_only_allows_aliases_to_previously_verified_targets(self):
        self.source.write_text(json.dumps(self.data))
        self.assertEqual(self.sync("--write", catalog_available=False), 3)
        self.assertEqual(self.public.read_bytes(), self.source.read_bytes())
        self.assertEqual(sync.read_feeds(self.root), {1: self.standard, 2: self.tiers})
