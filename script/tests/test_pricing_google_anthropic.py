import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pricing_google_anthropic import anthropic, google


CLAUDE = """
## Model pricing

| Model | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Claude Opus 5.5 | $4 / MTok | $5 / MTok | $8 / MTok | $0.20 / MTok | $20 / MTok |
| Claude Haiku 5.5 (for prompts up to 100,000 tokens) | $0.10 / MTok | $0.125 / MTok | $0.20 / MTok | $0.01 / MTok | $0.50 / MTok |
| Claude Haiku 5.5 (for prompts over 100,000 tokens) | $0.50 / MTok | $0.625 / MTok | $1 / MTok | $0.05 / MTok | $2.50 / MTok |

### Fast mode pricing
| Model | Input | Output |
| --- | --- | --- |
| Claude Opus 5.5 | $8 USD / MTok | $40 USD / MTok |

Prompt caching multipliers apply on top of fast mode pricing.

### Long context pricing

Claude 4.6 and later models (except Claude Haiku 5.5) include the full window at standard pricing.

Claude Haiku 5.5 is priced by prompt length: a request whose prompt is over 100,000 tokens pays higher prices. A request’s prompt length counts all of its input tokens, including cache reads and cache writes. Each request is priced on its own: a request over the threshold pays the higher prices.
"""


def gemini_page(input_price="$0.30 (text / image / video / audio)",
                output_price="$2.50", cache_price="$0.03",
                preamble="", model="gemini-3.5-flash-lite"):
    tick = chr(96)
    return (preamble + '\n## Example  {% id="' + model + '" %}\n\n*[' + tick + model + tick +
            '](/docs/models/' + model + ')*\n\n'
            '{% tab title="Standard" %}\n{% table %}\n'
            '* Feature\n* Free Tier\n* Paid Tier, per 1M tokens in USD\n\n---\n\n'
            '* Input price\n* Free of charge\n* ' + input_price + '\n\n---\n\n'
            '* Output price (including thinking tokens)\n* Free of charge\n* ' + output_price + '\n\n---\n\n'
            '* Context caching price\n* Not available\n* ' + cache_price + '\n'
            '$1.00 / 1,000,000 tokens per hour (storage price)\n\n---\n'
            '{% /table %}\n{% /tab %}\n')


class OfficialPricingTests(unittest.TestCase):
    def test_gemini_html_isolates_standard_paid_column_and_model(self):
        table = """Standard

<table>
<thead><tr><th>Feature</th><th>Free Tier</th><th>Paid Tier, per 1M tokens in USD</th></tr></thead>
<tbody>
<tr><th>Input price</th><th>Free</th><th>$2, prompts <= 200k tokens
$4, prompts > 200k tokens</th></tr>
<tr><td>Output price</td><td>Free</td><td>$12</td></tr>
<tr><td>Context caching price</td><td>Free</td><td>$0.20</td></tr>
</tbody>
</table>"""
        heading = "## Example {#gemini-test}\n*[`gemini-test`](/docs/models/gemini-test)*\n"
        other = "\n## Genie 4 {#genie-4}\n" + table
        entries, blocked = google(heading + table + "\nBatch\n" + table.split("\n", 1)[1] + other)
        self.assertFalse(blocked)
        self.assertEqual(entries["gemini-test"]["longContextFrom"], 200001)
        self.assertEqual(entries["gemini-test"]["longContext"]["input"], 4)
        for invalid in ("", table.replace("1M", "1K"), table + "\n" + table,
                        table.replace("<td>Free</td>", "")):
            entries, blocked = google(heading + invalid + other)
            self.assertFalse(entries)
            self.assertIn("gemini-test", blocked)

    def test_claude_extracts_fast_and_cache_write(self):
        entries, blocked = anthropic(CLAUDE)
        opus = entries["claude-opus-5-5"]
        self.assertEqual(opus["standard"], {"input": 4, "output": 20, "cacheRead": 0.2, "cacheWrite": 5})
        self.assertEqual(opus["fast"], 2)
        haiku = entries["claude-haiku-5-5"]
        self.assertEqual(haiku["longContextFrom"], 100001)
        self.assertEqual(haiku["standard"], {"input": 0.1, "output": 0.5, "cacheRead": 0.01, "cacheWrite": 0.125})
        self.assertEqual(haiku["longContext"], {"input": 0.5, "output": 2.5, "cacheRead": 0.05, "cacheWrite": 0.625})
        self.assertNotIn("claude-haiku-5-5", blocked)

    def test_claude_rejects_ambiguous_tiers(self):
        for modified in [
            CLAUDE.replace("over 100,000 tokens pays", "over 200,000 tokens pays"),
            CLAUDE.replace("including cache reads and cache writes", "without cache reads and cache writes"),
            CLAUDE.replace("for prompts over 100,000 tokens", "for prompts over 200,000 tokens"),
            CLAUDE.replace("$0.625 / MTok | $1 / MTok", "$0.625 / MTok | $1.50 / MTok"),
        ]:
            entries, blocked = anthropic(modified)
            self.assertNotIn("claude-haiku-5-5", entries)
            self.assertIn("claude-haiku-5-5", blocked)

    def test_claude_rejects_inconsistent_cache_fast_and_changed_policies(self):
        entries, blocked = anthropic(CLAUDE.replace("$8 / MTok | $0.20", "$9 / MTok | $0.20"))
        self.assertNotIn("claude-opus-5-5", entries)
        self.assertIn("claude-opus-5-5", blocked)
        entries, blocked = anthropic(CLAUDE.replace("$40 USD / MTok", "$60 USD / MTok"))
        self.assertNotIn("claude-opus-5-5", entries)
        self.assertIn("claude-opus-5-5", blocked)
        with self.assertRaises(ValueError):
            anthropic(CLAUDE.replace("at standard pricing", "at special prices"))
        with self.assertRaises(ValueError):
            anthropic("error")

    def test_claude_rejects_unknown_footnotes(self):
        entries, blocked = anthropic(CLAUDE.replace("$0.20 / MTok | $20 / MTok",
                                                    "$0.20 / MTok<sup>4</sup> | $20 / MTok"))
        self.assertNotIn("claude-opus-5-5", entries)
        self.assertIn("claude-opus-5-5", blocked)

    def test_claude_validates_cache_discount_footnote(self):
        fixture = CLAUDE.replace(
            "$0.20 / MTok | $20 / MTok", "$0.20 / MTok<sup>2</sup> | $20 / MTok"
        ).replace(
            "### Fast mode pricing",
            "*<sup>2 Cache hits and refreshes on Claude Opus 5.5 are priced at 0.05x the base input price.</sup>*\n\n### Fast mode pricing"
        )
        self.assertIn("claude-opus-5-5", anthropic(fixture)[0])
        for replacement in ["0.10x the base input price", "Claude Sonnet 5.5"]:
            modified = (fixture.replace("0.05x the base input price", replacement)
                        if replacement.startswith("0.") else
                        fixture.replace("on Claude Opus 5.5 are", "on " + replacement + " are"))
            entries, blocked = anthropic(modified)
            self.assertNotIn("claude-opus-5-5", entries)
            self.assertIn("claude-opus-5-5", blocked)

    def test_gemini_extracts_stable_text_prices(self):
        entries, blocked = google(gemini_page())
        self.assertFalse(blocked)
        self.assertEqual(entries["gemini-3.5-flash-lite"]["standard"],
                         {"input": 0.3, "output": 2.5, "cacheRead": 0.03})

    def test_gemini_rejects_threshold_scheduled_and_modality_prices(self):
        for price in ["$2.00, prompts <= 200k tokens",
                      "$2.00, prompts < 200k tokens\n$4.00, prompts > 200k tokens",
                      "$2.00, prompts <= 200k tokens\n$4.00, prompts > 300k tokens",
                      "$0.75 through December 31, 2026.\n$1.50 starting January 1, 2027.",
                      "$0.25 (text)\n$0.50 (audio)"]:
            entries, blocked = google(gemini_page(input_price=price))
            self.assertFalse(entries)
            self.assertIn("gemini-3.5-flash-lite", blocked)
        entries, blocked = google(gemini_page(preamble="cache writes on all Gemini 4 models; 95% read discount (0.05x)",
                                               model="gemini-4-carbon", cache_price="$0.015"))
        self.assertFalse(blocked)
        self.assertNotIn("cacheWrite", entries["gemini-4-carbon"]["standard"])
        entries, blocked = google(gemini_page(preamble="cache writes on all Gemini 4 models; 80% read discount (0.20x)",
                                               model="gemini-4-carbon"))
        self.assertFalse(entries)
        self.assertIn("gemini-4-carbon", blocked)
        with self.assertRaises(ValueError):
            google("error")

    def test_gemini_extracts_shared_prompt_threshold(self):
        page = gemini_page(input_price="$2.00, prompts <= 200k tokens\n$4.00, prompts > 200k tokens",
                           output_price="$12.00, prompts <= 200k tokens\n$18.00, prompts > 200k",
                           cache_price="$0.20, prompts <= 200k tokens\n$0.40, prompts > 200k")
        entries, blocked = google(page)
        self.assertFalse(blocked)
        entry = entries["gemini-3.5-flash-lite"]
        self.assertEqual(entry["longContextFrom"], 200001)
        self.assertEqual(entry["standard"], {"input": 2, "output": 12, "cacheRead": 0.2})
        self.assertEqual(entry["longContext"], {"input": 4, "output": 18, "cacheRead": 0.4})
        mismatch = page.replace("prompts <= 200k tokens\n$18.00, prompts > 200k",
                                "prompts <= 100k tokens\n$18.00, prompts > 100k")
        entries, blocked = google(mismatch)
        self.assertFalse(entries)
        self.assertIn("gemini-3.5-flash-lite", blocked)

    def test_gemini_rejects_missing_or_duplicate_rates(self):
        entries, blocked = google(gemini_page().replace("* Context caching price", "* Changed header"))
        self.assertFalse(entries)
        self.assertIn("gemini-3.5-flash-lite", blocked)
        entries, blocked = google(gemini_page() + gemini_page())
        self.assertFalse(entries)
        self.assertIn("gemini-3.5-flash-lite", blocked)


if __name__ == "__main__":
    unittest.main()
