import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pricing_xai_meta import xai, meta


GROK = """
### Text API Pricing

| Model | Context | Input / 1M tokens | Cached input / 1M tokens | Output / 1M tokens |
| --- | --- | --- | --- | --- |
| grok-new (< 200k prompt tokens) | 500k | $2.00 | $0.50 | $6.00 |
| grok-new (≥ 200k prompt tokens) | 500k | $4.00 | $1.00 | $12.00 |
| grok-flat | 500k | $1.00 | $0.10 | $2.00 |

Prices shown per million tokens. Models listed with two rows use long context pricing: requests whose prompt reaches the listed token threshold are billed at the higher rate for all tokens in the request.
"""

# The provider added a restricted beta with both discounted and list rates
# in the same cell on December 31. Neither is an unconditional rate.
GROK_BETA = GROK.replace(
    "| grok-new (<",
    "| grok-5-beta (Beta) (< 256k prompt tokens) | 576k | $1.00 (list price $2.00) | $0.10 (list price $0.20) | $3.00 (list price $6.00) |\n"
    "| grok-5-beta (Beta) (≥ 256k prompt tokens) | 576k | $2.00 (list price $4.00) | $0.20 (list price $0.40) | $6.00 (list price $12.00) |\n"
    "| grok-new (<",
) + "\n*Grok 5 Beta (`grok-5-beta`): Promotional pricing: 50% off list price during the beta; discounted rates shown.*\n"

META = """
## Model pricing

### Muse Spark

Models: `muse-spark-2.0` in Standard mode; `muse-spark-2.0-contributor` in Contributor mode.

| Usage | Contributor mode (per 1M tokens) | Standard mode (per 1M tokens) |
| --- | --- | --- |
| Cached input | $0.002 | $0.15 |
| Input | $0.10 | $1.25 |
| Output | $0.20 | $4.25 |

### Muse Ember

Models: `muse-ember-2.0` and `muse-ember-1.0`, in Standard mode only.

> NOTE: Muse Ember 2.0 (`muse-ember-2.0`) is free through December 15, 2026.

Muse Ember 2.0 (`muse-ember-2.0`) rates:

| Usage | Standard mode (per 1M tokens) |
| --- | --- |
| Cached input | $0.002 |
| Input | $0.07 |
| Output | $0.35 |

Muse Ember 1.0 (`muse-ember-1.0`) has two price tiers, and the input tokens set the tier, cached tokens included. A request with up to 200K input tokens is billed at the first rate. A request with more is billed at the long-context rates in full.

| Usage | Up to 200K input tokens (per 1M tokens) | Over 200K input tokens (per 1M tokens) |
| --- | --- | --- |
| Cached input | $0.004 | $0.012 |
| Input | $0.10 | $0.30 |
| Output | $0.50 | $1.50 |

### Token pricing notes

- No long-context premium on Muse Spark and Muse Wonder.
"""


META_STANDARD = """
## Model pricing

### Muse Wonder

Model: `muse-wonder-1.0`.

| Usage | Standard mode (per 1M tokens) |
| --- | --- |
| Cached input | $0.20 |
| Input | $4.00 |
| Output | $20.00 |

### Muse Spark

Models: `muse-spark-1.3`, `muse-spark-1.2`, and `muse-spark-1.1`, in Standard mode.

| Usage | Standard mode (per 1M tokens) |
| --- | --- |
| Cached input | $0.15 |
| Input | $1.25 |
| Output | $4.25 |

### Muse Ember

Models: `muse-ember-1.1` and `muse-ember-1.0`, in Standard mode only.

Muse Ember 1.1 has no long-context rates: it charges the same rate at any context length.

Muse Ember 1.1 (`muse-ember-1.1`) rates:

| Usage | Standard mode (per 1M tokens) |
| --- | --- |
| Cached input | $0.002 |
| Input | $0.07 |
| Output | $0.35 |

Muse Ember 1.0 (`muse-ember-1.0`): all input tokens set the tier, cached tokens included. A request with up to 200K input tokens uses the first rate. A request with more uses the long-context rate in full.

| Usage | Up to 200K input tokens (per 1M tokens) | Over 200K input tokens (per 1M tokens) |
| --- | --- | --- |
| Cached input | $0.004 | $0.012 |
| Input | $0.10 | $0.30 |
| Output | $0.50 | $1.50 |

### Token pricing notes

No long-context premium on Muse Wonder, Muse Spark, and Muse Ember 1.1.

### Muse Video

Model: `muse-video-2.0`. Billed by generated video duration.

| Usage | Price |
| --- | --- |
| Generated video | $0.08 per second |
| Input video | $0.08 per second |

### Segment Anything Model 3.1

| Usage | Price |
| --- | --- |
| Image segmentation | $2.50 per 1,000 images |
"""


class PricingXaiMetaTests(unittest.TestCase):
    def test_grok_boundary_and_flat(self):
        entries, blocked = xai(GROK)
        self.assertEqual(blocked, {})
        self.assertEqual(entries["grok-new"]["longContextFrom"], 200000)
        self.assertEqual(entries["grok-new"]["longContext"]["cacheRead"], 1)
        self.assertEqual(entries["grok-flat"]["standard"]["output"], 2)
        self.assertNotIn("longContext", entries["grok-flat"])

    def test_grok_rejects_missing_tier_or_wrong_policy(self):
        incomplete = GROK.replace("| grok-new (≥ 200k prompt tokens) | 500k | $4.00 | $1.00 | $12.00 |", "")
        entries, blocked = xai(incomplete)
        self.assertNotIn("grok-new", entries)
        self.assertIn("grok-new", blocked)
        with self.assertRaises(ValueError):
            xai(GROK.replace("all tokens in the request", "tokens past the threshold"))

    def test_grok_rejects_duplicates_and_ambiguous_prices(self):
        with self.assertRaises(ValueError):
            xai(GROK.replace("| grok-flat", "| grok-flat | 500k | $1 | $0.1 | $2 |\n| grok-flat"))
        with self.assertRaises(ValueError):
            xai(GROK.replace("$2.00", "$2.00 or $3"))
        entries, blocked = xai(GROK + "\ngrok-new is free until December 15.\n")
        self.assertNotIn("grok-new", entries)
        self.assertIn("grok-new", blocked)

    def test_grok_beta_promotion_does_not_block_other_models(self):
        entries, blocked = xai(GROK_BETA)
        self.assertEqual(entries, xai(GROK)[0])
        self.assertEqual(blocked, {"grok-5-beta": "restricted beta promotional price"})

    def test_grok_beta_rejects_unconfirmed_or_changed_promotion(self):
        for page in (
            GROK_BETA.replace("50% off list price during the beta", "special rates"),
            GROK_BETA.replace("$1.00 (list price $2.00)", "$1.00 (list price $3.00)"),
            GROK_BETA.replace("≥ 256k prompt tokens", "≥ 257k prompt tokens"),
            GROK_BETA.replace("grok-5-beta (Beta)", "grok-6-beta (Beta)"),
            GROK_BETA.replace("| grok-5-beta (Beta) (≥ 256k prompt tokens) | 576k | $2.00 (list price $4.00) | $0.20 (list price $0.40) | $6.00 (list price $12.00) |", ""),
        ):
            with self.subTest(page=page), self.assertRaises(ValueError):
                xai(page)

    def test_grok_beta_may_become_unconditional(self):
        stable = GROK.replace("grok-new", "grok-5-beta")
        entries, blocked = xai(stable)
        self.assertIn("grok-5-beta", entries)
        self.assertEqual(blocked, {})
        still_promotional = stable + "\n`grok-5-beta`: Promotional pricing during the beta.\n"
        entries, blocked = xai(still_promotional)
        self.assertNotIn("grok-5-beta", entries)
        self.assertIn("grok-5-beta", blocked)

    def test_meta_mode_isolation_and_boundary(self):
        entries, blocked = meta(META)
        self.assertEqual(entries["muse-spark-2.0"]["standard"]["input"], 1.25)
        self.assertEqual(entries["muse-spark-2.0-contributor"]["standard"]["input"], 0.1)
        self.assertEqual(entries["muse-ember-1.0"]["longContextFrom"], 200001)
        self.assertEqual(entries["muse-ember-1.0"]["longContext"]["output"], 1.5)
        self.assertIn("muse-ember-2.0", blocked)
        self.assertNotIn("muse-ember-2.0", entries)

    def test_meta_rejects_missing_context_policy_and_ambiguous_mode(self):
        entries, blocked = meta(META.replace("No long-context premium on Muse Spark and Muse Wonder.", ""))
        self.assertNotIn("muse-spark-2.0", entries)
        self.assertIn("muse-spark-2.0", blocked)
        entries, blocked = meta(META.replace("in Contributor mode.", "under another mode."))
        self.assertNotIn("muse-spark-2.0-contributor", entries)
        self.assertIn("muse-spark-2.0-contributor", blocked)

    def test_meta_current_standard_prices_ignore_media_tables(self):
        entries, blocked = meta(META_STANDARD)
        self.assertEqual(blocked, {})
        self.assertEqual(set(entries), {
            "muse-wonder-1.0", "muse-spark-1.1", "muse-spark-1.2", "muse-spark-1.3",
            "muse-ember-1.0", "muse-ember-1.1",
        })
        self.assertEqual(entries["muse-wonder-1.0"]["standard"],
                         {"input": 4, "output": 20, "cacheRead": .20})
        self.assertEqual(entries["muse-spark-1.3"]["standard"],
                         {"input": 1.25, "output": 4.25, "cacheRead": .15})
        self.assertEqual(entries["muse-ember-1.1"]["standard"],
                         {"input": .07, "output": .35, "cacheRead": .002})
        self.assertNotIn("longContext", entries["muse-ember-1.1"])
        self.assertEqual(entries["muse-ember-1.0"]["longContextFrom"], 200001)
        self.assertEqual(entries["muse-ember-1.0"]["longContext"]["output"], 1.5)

    def test_meta_standard_does_not_guess_policy_or_accept_unknown_categories(self):
        page = META_STANDARD.replace("No long-context premium on Muse Wonder, Muse Spark, and Muse Ember 1.1.", "")
        entries, blocked = meta(page)
        self.assertNotIn("muse-spark-1.3", entries)
        self.assertIn("muse-wonder-1.0", blocked)
        page = page.replace("Muse Ember 1.1 has no long-context rates: it charges the same rate at any context length.", "")
        entries, blocked = meta(page)
        self.assertNotIn("muse-ember-1.1", entries)
        self.assertIn("muse-ember-1.1", blocked)
        for extra in ("| Input | $0.99 |", "| Web Search | $0.99 |"):
            with self.subTest(extra=extra), self.assertRaisesRegex(ValueError, "usage category"):
                meta(META_STANDARD.replace("| Input | $4.00 |", "| Input | $4.00 |\n" + extra))

    def test_meta_invalid_table_fails_closed(self):
        with self.assertRaises(ValueError):
            meta(META.replace("| Input | $0.10 | $1.25 |", "| Other | $0.10 | $1.25 |"))
        with self.assertRaises(ValueError):
            meta(META.replace("| Output | $0.50 | $1.50 |", "| Output | $0.50 |"))


if __name__ == "__main__":
    unittest.main()
