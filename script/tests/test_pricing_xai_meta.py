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

    def test_meta_invalid_table_fails_closed(self):
        with self.assertRaises(ValueError):
            meta(META.replace("| Input | $0.10 | $1.25 |", "| Other | $0.10 | $1.25 |"))
        with self.assertRaises(ValueError):
            meta(META.replace("| Output | $0.50 | $1.50 |", "| Output | $0.50 |"))


if __name__ == "__main__":
    unittest.main()
