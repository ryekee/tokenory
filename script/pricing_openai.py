# [INPUT]: OpenAI's official text token pricing tables in Markdown.
# [OUTPUT]: Tokenory entries for standard, Fast and Ultrafast requests.
# [POS]: Verify the inclusive short-context cutoff, whole-request long rates and speed multipliers.
import re
from decimal import Decimal

OPENAI_URL = "https://developers.openai.com/api/docs/pricing"
OPENAI_FETCH_URL = OPENAI_URL + ".md"
COLUMNS = ["model"] + [
    context + " context " + kind for context in ("short", "long")
    for kind in ("input", "output", "cached input", "30m write", "12h write")
]


def _table(text, speed):
    parts = text.split("### " + speed + " pricing data")
    if len(parts) != 2:
        raise ValueError(f"missing or duplicate {speed} table")
    table = parts[1].lstrip().split("\n\n", 1)[0]
    rows = [[c.strip() for c in line.strip().strip("|").split("|")] for line in table.splitlines()]
    if len(rows) < 3 or [c.lower() for c in rows[0]] != COLUMNS or not all(
        re.fullmatch(r":?-+:?", cell) for cell in rows[1]
    ):
        raise ValueError(f"unexpected {speed} pricing columns")
    result = {}
    for name, *fields in rows[2:]:
        if re.fullmatch(r"gpt-5\.[45](-pro)? \(<272K context length\)", name):
            continue  # Older short-only speed offerings use a different layout.
        if not re.fullmatch(r"gpt-[a-z0-9.-]+", name) or name in result or len(fields) != 10:
            raise ValueError(f"invalid or repeated {speed} model")
        if not all(re.fullmatch(r"\$\d+(?:\.\d+)?", x) and Decimal(x[1:]) > 0 for x in fields):
            raise ValueError(f"missing {speed} price for {name}")
        result[name] = [Decimal(x[1:]) for x in fields]
    if not result:
        raise ValueError(f"empty {speed} table")
    return result


def openai(text):
    thresholds = (
        "Short context: ≤272K input tokens. Long context: >272K input tokens.",
        "Use **Short** for up to 272,000 input tokens. Above that, use **Long** where available.",
        ("For models and service tiers with **Long** rates, use **Short** for requests with up to "
         "272,000 input tokens, including cached input. Above 272,000 input tokens, "
         "Long rates apply to all input and output tokens in that request."),
    )
    intro = text.split("### Standard pricing data", 1)[0]
    if not any(rule in intro for rule in thresholds) or "Prices per 1M tokens" not in intro:
        raise ValueError("unrecognized context threshold or currency units")
    standard = _table(text, "Standard")
    speeds = {s.lower(): _table(text, s) for s in ("Fast", "Ultrafast")}
    promo = "Promotional Ultrafast pricing for GPT-6.2 Astra and Sol ends February 28, 2027 (Pacific time). Starting March 1, Ultrafast costs 6× the Standard rate for these models."
    speed_notes = text.split("### Ultrafast pricing data")[1].split("### Batch pricing data")[0]
    if re.search(r"promot|until|starting|effective|ends?\b", speed_notes.replace(promo, ""), re.I):
        raise ValueError("unrecognized Ultrafast schedule")

    def rates(fields):
        # The app cannot distinguish 30-minute from 12-hour cache writes.
        # Omit both write rates. A non-zero write must remain unpriced.
        return dict(zip(("input", "output", "cacheRead"), map(float, fields[:3])))

    entries, blocked = {}, {}
    for model, values in standard.items():
        entry = dict(provider="openai", model=model, source=OPENAI_URL,
                     standard=rates(values), longContext=rates(values[5:]))
        for speed, table in speeds.items():
            if model not in table:
                continue
            factors = {x / y for x, y in zip(table[model], values)}
            if len(factors) != 1:
                blocked[model] = "speed multiplier differs across token categories or context ranges"
                break
            entry[speed] = float(factors.pop())
        if model in ("gpt-6.2-astra", "gpt-6.2-sol") and promo in speed_notes:
            if entry.get("ultrafast") != 3:
                blocked[model] = "unexpected promotion multiplier"
            entry["ultrafastChange"] = {"effectiveAt": "2027-03-01T00:00:00-08:00", "multiplier": 6}
        if model not in blocked:
            entries[model] = entry
    for table in speeds.values():
        for model in table.keys() - standard.keys():
            blocked[model] = "speed tier without a standard price"
    return entries, blocked
