# [INPUT]: Synthetic official tables, comparison prices and previously published entries.
# [OUTPUT]: Checks discovery, channel selection, version monotonicity and no-loss publication.
# [POS]: Offline tests for the scheduled pricing job.
import copy
import datetime as dt
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import pricing_openai as oa
import sync_pricing as sync


def page():
    md = "Prices per 1M tokens.\nShort context: ≤272K input tokens. Long context: >272K input tokens.\n"
    for speed, n, model in (("Standard", 1, "gpt-test"), ("Fast", 2, "gpt-test"),
                            ("Ultrafast", 6, "gpt-existing")):
        md += f"\n### {speed} pricing data\n\n| " + " | ".join(oa.COLUMNS) + " |\n"
        md += "| " + " | ".join(["---"] * 11) + " |\n"
        md += f"| {model} | " + " | ".join(f"${v*n}" for v in (8, 40, .4, 10, 20, 16, 60, .8, 20, 40)) + " |\n"
    return md


def current_openai_page():
    return page().replace(
        "Short context: ≤272K input tokens. Long context: >272K input tokens.",
        "For models and service tiers with **Long** rates, use **Short** for requests with up to "
        "272,000 input tokens, including cached input. Above 272,000 input tokens, "
        "Long rates apply to all input and output tokens in that request.")


class SyncTests(unittest.TestCase):
    def setUp(self):
        self.now = dt.datetime(2026, 12, 12, tzinfo=dt.timezone.utc)
        self.row = oa.openai(page())[0]["gpt-test"]
        self.live = dict(self.row, model="gpt-existing")
        self.feeds = {
            1: dict(schemaVersion=1, revision=7, effectiveAt="2026-01-01T00:00:00Z", entries=[self.live]),
            2: dict(schemaVersion=2, revision=0, entries=[])}
        self.cost = dict(input=8, output=40, cache_read=.4,
                         tiers=[dict(input=16, output=60, cache_read=.8, tier=dict(type="context", size=272000))])
        self.catalog = {"openai": {"models": {
            id: dict(id=id, cost=self.cost) for id in ("gpt-existing", "gpt-test")}}}

    def plan(self, now=None):
        rows = {"gpt-existing": self.live, "gpt-test": self.row}
        return sync.plan(self.feeds, {"openai": (rows, {})}, self.catalog, now or self.now)

    def test_short_context_prose_preserves_inclusive_threshold_and_units(self):
        current = page().replace(
            "Short context: ≤272K input tokens. Long context: >272K input tokens.",
            "Use **Short** for up to 272,000 input tokens. Above that, use **Long** where available.")
        self.assertEqual(oa.openai(current), oa.openai(page()))
        for changed in (current.replace("272,000", "273,000"), current.replace("1M", "1K"),
                        current.replace("up to", "less than")):
            with self.assertRaises(ValueError):
                oa.openai(changed)

    def test_current_openai_context_rule_preserves_existing_rates(self):
        current = current_openai_page()
        self.assertEqual(oa.openai(current), oa.openai(page()))

    def test_current_openai_context_rule_treats_semantic_changes_as_review(self):
        current = current_openai_page()
        for old, new in (("up to", "fewer than"), ("Above 272,000", "Above 273,000"),
                         ("including cached input", "excluding cached input"),
                         ("all input and output tokens in that request", "just the excess input tokens"),
                         ("Prices per 1M tokens.", "Prices per 1K tokens.")):
            with self.subTest(new=new), self.assertRaisesRegex(ValueError, "context threshold or currency units"):
                oa.openai(current.replace(old, new))

    def test_tables_and_unsupported_write_duration(self):
        self.assertEqual(self.row["fast"], 2)
        self.assertNotIn("ultrafast", self.row)
        self.assertNotIn("cacheWrite", self.row["standard"])
        self.assertEqual(self.row["longContext"], {"input": 16, "output": 60, "cacheRead": .8})
        for text in (page().replace("≤272K", "<272K"), page().replace("long context input", "output"),
                     page().replace("Fast pricing data", "Priority pricing data")):
            with self.assertRaises(ValueError):
                oa.openai(text)
        _, blocked = oa.openai(page().replace("$120", "$121"))
        self.assertIn("gpt-test", blocked)

    def test_append_preserves_old_and_second_run_is_noop(self):
        before = copy.deepcopy(self.feeds)
        outputs, errors, _ = self.plan()
        self.assertFalse(errors)
        self.assertEqual(self.feeds, before)
        self.feeds[1] = json.loads(outputs["pricing.json"])
        self.assertEqual(self.feeds[1]["revision"], 8)
        self.assertEqual(self.feeds[1]["entries"], [self.live, self.row])
        self.assertEqual(self.plan(), ({}, [], []))

    def test_catalog_identity_rate_threshold_or_missing_speed_blocks(self):
        for bad in ([("input", 9)], [("cache_read", 0)], [("tiers", [])]):
            saved = copy.deepcopy(self.cost)
            self.cost.update(bad)
            self.assertFalse(self.plan()[0])
            self.assertTrue(self.plan()[1])
            self.cost.update(saved)
        self.cost["tiers"][0]["tier"]["size"] = 200000
        self.assertFalse(self.plan()[0])
        self.cost["tiers"][0]["tier"]["size"] = 272000
        self.catalog["openai"]["models"]["gpt-test"]["id"] = "alias"
        self.assertFalse(self.plan()[0])
        self.catalog["openai"]["models"]["gpt-test"]["id"] = "gpt-test"
        self.feeds[1]["entries"].append(dict(self.row, ultrafast=3))
        self.assertFalse(self.plan()[0])
        self.assertTrue(self.plan()[1])

    def test_partial_failure_never_removes_pending_or_existing_prices(self):
        outputs, errors, _ = sync.plan(self.feeds, {"openai": ({"gpt-test": self.row},
                                  {"gpt-future": "unknown discount"})}, self.catalog, self.now)
        self.assertEqual(len(errors), 2)
        self.assertEqual(json.loads(outputs["pricing.json"])["entries"][0], self.live)

    def test_comparison_catalog_can_signal_a_launch_but_cannot_publish_it(self):
        self.catalog["openai"]["models"]["gpt-next"] = {
            "id": "gpt-next", "release_date": "2026-12-12", "cost": self.cost,
            "modalities": {"output": ["text"]}}
        outputs, errors, _ = self.plan()
        self.assertIn("gpt-next", errors[0])
        self.assertNotIn(b"gpt-next", outputs["pricing.json"])

    def test_variable_boundary_cannot_leak_into_v1(self):
        grok = dict(self.row, provider="xai", source=sync.XAI_URL, model="grok-test", longContextFrom=200000)
        self.cost["tiers"][0]["tier"]["size"] = 200000
        catalog = {"xai": {"models": {"grok-test": dict(id="grok-test", cost=self.cost)}}}
        outputs, errors, _ = sync.plan(self.feeds, {"xai": ({"grok-test": grok}, {})}, catalog, self.now)
        self.assertFalse(errors)
        self.assertEqual(set(outputs), {"pricing-tiers.json"})
        self.assertEqual(json.loads(outputs["pricing-tiers.json"])["entries"], [grok])
        grok["longContextFrom"] += 1
        with self.assertRaises(ValueError):
            sync.verify(grok, catalog)

    def test_same_policy_can_update_with_matching_rates(self):
        self.feeds[1]["entries"].append(dict(self.row, standard=dict(self.row["standard"], input=9)))
        output, errors, _ = self.plan()
        self.assertFalse(errors)
        self.assertEqual(json.loads(output["pricing.json"])["entries"][1], self.row)

    def test_promotion_survives_before_cutoff_then_flattens(self):
        entry = dict(self.row, ultrafast=3, ultrafastChange=dict(effectiveAt="2027-03-01T00:00:00-08:00", multiplier=6))
        self.assertEqual(sync.normalize_promotion(entry, self.now), entry)
        after = sync.normalize_promotion(entry, dt.datetime(2027, 3, 1, 8, tzinfo=dt.timezone.utc))
        self.assertEqual(after["ultrafast"], 6)
        self.assertNotIn("ultrafastChange", after)

    def test_meta_retirement_preserves_history_without_masking_new_disappearances(self):
        def old_rate(model):
            return dict(provider="meta", model=model, source=sync.META_URL,
                        standard=dict(input=.10, output=.20, cacheRead=.002))
        retired = [old_rate(f"muse-spark-{v}-contributor") for v in ("1.2", "1.3")]
        unexpected = old_rate("muse-spark-1.4-contributor")
        self.feeds[1]["entries"].extend([*retired, unexpected])
        now = dt.datetime(2026, 12, 17, tzinfo=dt.timezone.utc)
        meta = ({}, {})
        outputs, errors, _ = sync.plan(self.feeds, {"meta": meta}, self.catalog, self.now)
        self.assertFalse(outputs)
        self.assertEqual(len(errors), 3)
        outputs, errors, _ = sync.plan(self.feeds, {"meta": meta}, self.catalog, now)
        self.assertFalse(outputs)
        self.assertEqual(errors, ["meta/muse-spark-1.4-contributor: missing from official source"])
        standard = dict(old_rate("muse-spark-1.3"), standard=dict(input=1.25, output=4.25, cacheRead=.15))
        catalog = {"meta": {"models": {"muse-spark-1.3": {
            "id": "muse-spark-1.3", "cost": dict(input=1.25, output=4.25, cache_read=.15)}}}}
        outputs, errors, _ = sync.plan(self.feeds, {"meta": ({"muse-spark-1.3": standard}, {})}, catalog, now)
        self.assertEqual(len(errors), 1)
        entries = json.loads(outputs["pricing.json"])["entries"]
        self.assertEqual(entries[1:3], retired)
        self.assertEqual(entries[-1], standard)

    def test_reviewed_xai_beta_only_deferred_while_unpublished_and_promotional(self):
        model = "grok-5-beta"
        reason = "restricted beta promotional price"
        parsed = {"xai": ({}, {model: reason})}
        outputs, errors, skipped = sync.plan(self.feeds, parsed, {}, self.now)
        self.assertEqual((outputs, errors, skipped), ({}, [], [f"xai/{model}: {reason}"]))
        # An unrelated model or changed reason remains a review.
        for blocked in ({"grok-6-beta": reason}, {model: "incomplete or mismatched context tiers"}):
            outputs, errors, skipped = sync.plan(self.feeds, {"xai": ({}, blocked)}, {}, self.now)
            self.assertEqual(outputs, {})
            self.assertTrue(errors)
            self.assertFalse(skipped)
        # Once published, even the same promotion cannot be silently deferred.
        self.feeds[2]["entries"].append(dict(provider="xai", model=model, source=sync.XAI_URL))
        outputs, errors, skipped = sync.plan(self.feeds, parsed, {}, self.now)
        self.assertEqual(outputs, {})
        self.assertEqual(errors, [f"xai/{model}: {reason}"])
        self.assertFalse(skipped)

    def test_duplicate_published_id_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "pricing.json").write_text(json.dumps(self.feeds[1]))
            (root / "pricing-tiers.json").write_text(json.dumps(dict(self.feeds[1], schemaVersion=2)))
            with self.assertRaises(ValueError):
                sync.read_feeds(root)
