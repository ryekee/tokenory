# [INPUT]: Anthropic and Gemini official pricing documentation in Markdown with embedded HTML tables.
# [OUTPUT]: Price-feed entries, explicit long-context thresholds and models requiring investigation.
# [POS]: Extract only text-token rules the deployed worker can represent.
"""Read public price pages. The caller must independently verify model IDs."""
import re
from decimal import Decimal

ANTHROPIC_URL = "https://platform.claude.com/docs/en/about-claude/pricing"
ANTHROPIC_FETCH_URL = ANTHROPIC_URL + ".md"
GOOGLE_URL = "https://ai.google.dev/gemini-api/docs/pricing"
GOOGLE_FETCH_URL = "https://aistudio.google.com/docs/pricing.md"
_AMOUNT = re.compile(r"\$\s*([0-9]+(?:\.[0-9]+)?)")
_MODEL = re.compile(r"^Claude\s+([A-Za-z]+)\s+(\d+(?:\.\d+)?)\b", re.I)


def _amount(text):
    values = _AMOUNT.findall(text)
    if len(values) != 1:
        raise ValueError("expected one USD amount")
    value = Decimal(values[0])
    if value <= 0:
        raise ValueError("price must be positive")
    return value


def _id(name):
    match = _MODEL.match(name.strip())
    return ("claude-" + match.group(1).lower() + "-" + match.group(2).replace(".", "-")) if match else None


def _section(text, title):
    match = re.search(r"(?im)^#{2,3}\s+" + re.escape(title) + r"\s*$", text)
    if not match:
        raise ValueError("missing section " + title)
    end = re.search(r"(?m)^#{1,3}\s+", text[match.end():])
    return text[match.end():match.end() + end.start()] if end else text[match.end():]


def _table(section, headings):
    lines = section.splitlines()
    for i, line in enumerate(lines):
        cells = [c.strip().lower() for c in line.strip().strip("|").split("|")]
        if cells == headings and i + 1 < len(lines) and re.match(r"^\s*\|?\s*:?-+", lines[i + 1]):
            rows = []
            for row in lines[i + 2:]:
                if not row.strip().startswith("|"):
                    break
                fields = [c.strip() for c in row.strip().strip("|").split("|")]
                if len(fields) != len(headings):
                    raise ValueError("invalid pricing table row")
                rows.append(fields)
            if rows:
                return rows
    raise ValueError("missing pricing table")


def anthropic(text):
    """Return Claude text model entries and blocked model IDs."""
    model_section = _section(text, "Model pricing")
    rows = _table(model_section, ["model", "base input tokens", "5m cache writes",
                                  "1h cache writes", "cache hits and refreshes", "output tokens"])
    fast_section = _section(text, "Fast mode pricing")
    fast = {}
    for name, input_cell, output_cell in _table(fast_section, ["model", "input", "output"]):
        model = _id(name)
        if not model or model in fast:
            raise ValueError("unrecognized or duplicate fast model")
        fast[model] = (_amount(input_cell), _amount(output_cell))
    long_section = _section(text, "Long context pricing")
    if not re.search(r"Claude 4\.6 and later models.*?at standard pricing", long_section, re.S | re.I):
        raise ValueError("long-context policy missing or changed")
    if not re.search(r"Prompt caching multipliers.*?apply on top of fast mode", fast_section, re.S | re.I):
        raise ValueError("fast cache pricing policy missing or changed")

    entries, blocked, seen, tiered = {}, {}, set(), {}
    for name, input_cell, write5_cell, write1_cell, read_cell, output_cell in rows:
        model = _id(name)
        if model is None:
            raise ValueError("unrecognized model in pricing table")
        tier = re.fullmatch(r"Claude\s+[A-Za-z]+\s+\d+(?:\.\d+)?\s+\(for prompts (up to|over) ([\d,]+) tokens\)", name, re.I)
        if tier:
            tiered.setdefault(model, []).append((tier.group(1).lower(), int(tier.group(2).replace(",", "")), name,
                                                   input_cell, write5_cell, write1_cell, read_cell, output_cell))
            continue
        if model in seen:
            entries.pop(model, None)
            blocked[model] = "multiple prompt-length prices cannot be represented"
            continue
        seen.add(model)
        if "retired" in name.lower():
            continue
        if re.search(r"\b(?:prompts?|tokens?|context|tier)\b", name, re.I):
            blocked[model] = "context-dependent price cannot be represented"
            continue
        match = _MODEL.match(name.strip())
        if Decimal(match.group(2)) < Decimal("4.6"):
            blocked[model] = "long-context rule is not covered by the published guarantee"
            continue
        try:
            base, write5, write1, read, output = map(_amount, (input_cell, write5_cell, write1_cell, read_cell, output_cell))
            if write1 != base * 2 or write5 > write1:
                raise ValueError("unsupported 1-hour cache write rule")
            for cell in (input_cell, write5_cell, write1_cell, read_cell, output_cell):
                for ref in re.findall(r"<sup>(.*?)</sup>", cell, re.I):
                    note = re.search(r"<sup>" + ref + r"\s+(.*?)</sup>", model_section, re.S | re.I)
                    if not note:
                        raise ValueError("unknown price footnote")
                    description = note.group(1)
                    if ref in ("1", "2"):
                        expected = Decimal("0.025") if ref == "1" else Decimal("0.05")
                        if (not re.search(r"\b" + re.escape(name.split(" (")[0]) + r"\b", description, re.I)
                                or not re.search(r"\b" + str(expected) + r"x\s+the base input price", description, re.I)
                                or read != base * expected):
                            raise ValueError("cache read footnote does not match model and price")
                    elif ref == "3":
                        if not ("is now the standard price" in description and "will not occur" in description):
                            raise ValueError("scheduled price footnote")
                    else:
                        raise ValueError("unknown price footnote")
            standard = {"input": float(base), "output": float(output),
                        "cacheRead": float(read), "cacheWrite": float(write5)}
            entry = {"provider": "anthropic", "model": model, "source": ANTHROPIC_URL, "standard": standard}
            if model in fast:
                input_fast, output_fast = fast[model]
                if input_fast / base != output_fast / output:
                    raise ValueError("fast rates do not share a multiplier")
                entry["fast"] = float(input_fast / base)
            entries[model] = entry
        except ValueError as exc:
            blocked[model] = str(exc)
    for model, values in tiered.items():
        try:
            if model in seen or len(values) != 2:
                raise ValueError("incomplete or conflicting prompt-length tiers")
            parts = {item[0]: item for item in values}
            if set(parts) != {"up to", "over"} or parts["up to"][1] != parts["over"][1]:
                raise ValueError("inconsistent prompt-length threshold")
            threshold = parts["over"][1]
            if threshold <= 0:
                raise ValueError("invalid prompt-length threshold")
            name = parts["over"][2].split(" (")[0]
            # Require the official prose to state both the request boundary and
            # the inclusion of cached and cache-written prompt tokens.
            matching_rule = re.search(
                re.escape(name) + r" is priced by prompt length: a request whose prompt is over ([\d,]+) tokens pays higher prices\."
                r" A request’s prompt length counts all of its input tokens, including cache reads and cache writes\."
                r" Each request is priced on its own:", long_section, re.I)
            if not matching_rule or int(matching_rule.group(1).replace(",", "")) != threshold:
                raise ValueError("prompt-length scope or boundary not confirmed")
            def rates(item):
                base, write5, write1, read, output = map(_amount, item[3:])
                if write1 != base * 2 or write5 > write1 or any("<sup>" in field for field in item[3:]):
                    raise ValueError("unsupported tiered cache rule or footnote")
                return {"input": float(base), "output": float(output),
                        "cacheRead": float(read), "cacheWrite": float(write5)}
            standard = rates(parts["up to"])
            long_context = rates(parts["over"])
            entry = {"provider": "anthropic", "model": model, "source": ANTHROPIC_URL,
                     "standard": standard, "longContext": long_context, "longContextFrom": threshold + 1}
            if model in fast:
                raise ValueError("tiered fast pricing needs separate validation")
            entries[model] = entry
        except ValueError as exc:
            entries.pop(model, None)
            blocked[model] = str(exc)
        seen.add(model)
    if not seen:
        raise ValueError("empty Claude pricing table")
    for model in fast.keys() - seen:
        blocked[model] = "fast model missing from standard pricing"
    return entries, blocked


def _google_amount(body):
    lines = [line.strip() for line in body.splitlines() if line.strip()]
    if not lines:
        raise ValueError("missing paid rate")
    if any(re.search(r"\b(?:through|starting|until|after|before|per hour|per day|effective)\b", line, re.I)
           for line in lines if "storage price" not in line.lower()):
        raise ValueError("scheduled, threshold or time-based rate")
    if any("storage price" in line.lower() and re.search(r"\b(?:through|starting|until|after|before)\b", line, re.I) for line in lines):
        raise ValueError("scheduled cache rate")
    prices = [line for line in lines if "storage price" not in line.lower()
              and line.lower() != "implicit caching only (explicit caching is not supported)."]
    if len(prices) == 1:
        if re.search(r"\b(?:prompts?|tokens?|context)\b.*(?:[<>]=?|\b(?:above|below|over|up to)\b)", prices[0], re.I):
            raise ValueError("incomplete prompt threshold")
        return _amount(prices[0]), None, None
    # This page defines the boundary as a property of the complete prompt.
    # Do not accept a third price, a different operator, or another unit.
    if len(prices) != 2:
        raise ValueError("multiple prices or unsupported modalities")
    patterns = [
        r"^\$\s*([0-9]+(?:\.[0-9]+)?),\s*prompts\s*<=\s*([0-9]+)k(?:\s+tokens)?$",
        r"^\$\s*([0-9]+(?:\.[0-9]+)?),\s*prompts\s*>\s*([0-9]+)k(?:\s+tokens)?$",
    ]
    low, high = [re.fullmatch(pattern, line, re.I) for pattern, line in zip(patterns, prices)]
    if not low or not high or low.group(2) != high.group(2):
        raise ValueError("unsupported prompt threshold or modalities")
    return _amount("$" + low.group(1)), _amount("$" + high.group(1)), int(low.group(2)) * 1000 + 1


def _google_rows(section):
    """Read only the Standard tier, preserving multi-line paid cells."""
    tables = re.findall(r"(?ms)^Standard[ \t]*\n\s*<table>(.*?)</table>", section)
    tabs = re.findall(r'\{%\s*tab title="Standard"\s*%\}(.*?)\{%\s*/tab\s*%\}', section, re.S)
    if len(tables) + len(tabs) != 1:
        raise ValueError("missing or duplicate standard pricing table")
    if tables:
        rows = [[cell.strip() for _, cell in re.findall(r"<(th|td)>(.*?)</\1>", row, re.S)]
                for row in re.findall(r"<tr>(.*?)</tr>", tables[0], re.S)]
    else:
        rows = [re.split(r"(?m)^\* +", row)[1:] for row in re.split(r"(?m)^\s*---\s*$", tabs[0])]
    if not rows or len(rows[0]) != 3 or rows[0][2].strip() != "Paid Tier, per 1M tokens in USD":
        raise ValueError("missing per-million USD header")
    return rows[1:]


def google(text):
    """Return Gemini text model entries and blocked model IDs."""
    headings = list(re.finditer(
        r'(?m)^## +.*?\{(?:%\s*id="gemini-[a-z0-9.-]+"\s*%|#gemini-[a-z0-9.-]+)\}[ \t]*$', text))
    if not headings:
        raise ValueError("missing Gemini model sections")
    entries, blocked = {}, {}
    for heading in headings:
        section = text[heading.end():].split("\n## ", 1)[0]
        ids = set(re.findall(r'\[' + chr(96) + r'(gemini-[a-z0-9.\-]+)' + chr(96) + r'\]\(/docs/models/[^)]+\)', section))
        for model in sorted(ids):
            if re.search(r"(?:live|transcrib|tts|image|audio|robotic|embedding|decision)", model):
                continue
            if model in entries or model in blocked:
                entries.pop(model, None)
                blocked[model] = "duplicate model sections"
                continue
            if re.search(r"\b(?:deprecated|retired|automatically route)\b", section, re.I):
                blocked[model] = "model deprecation or routing change"
                continue
            try:
                prices = {}
                for cells in _google_rows(section):
                    if not cells:
                        continue
                    label = cells[0].strip().lower()
                    kind = ("input" if label.startswith("input price") else
                            "output" if label.startswith("output price") else
                            "cacheRead" if label.startswith("context caching price") else None)
                    if kind:
                        if kind in prices:
                            raise ValueError("duplicate price category")
                        if len(cells) != 3:
                            raise ValueError("unexpected pricing columns")
                        prices[kind] = _google_amount(cells[2])
                if set(prices) != {"input", "output", "cacheRead"}:
                    raise ValueError("incomplete text-token prices")
                preamble = text[:headings[0].start()]
                if model.startswith("gemini-4-") and re.search(r"cache writes on all Gemini 4 models", preamble, re.I):
                    if (not re.search(r"95% read discount \(0\.05x\)", preamble, re.I)
                            or prices["cacheRead"][0] != prices["input"][0] * Decimal("0.05")):
                        raise ValueError("announced Gemini 4 cache discount changed")
                thresholds = {value[2] for value in prices.values() if value[2] is not None}
                if len(thresholds) > 1:
                    raise ValueError("inconsistent category thresholds")
                entry = {"provider": "google", "model": model, "source": GOOGLE_URL,
                         "standard": {key: float(value[0]) for key, value in prices.items()}}
                if thresholds:
                    entry["longContextFrom"] = thresholds.pop()
                    entry["longContext"] = {
                        key: float(value[1] if value[1] is not None else value[0])
                        for key, value in prices.items()
                    }
                # The feed intentionally omits cacheWrite. A worker must mark any
                # populated cache-write category unpriced, including after the
                # announced Gemini 4 write-fee change.
                entries[model] = entry
            except ValueError as exc:
                blocked[model] = str(exc)
    if not entries and not blocked:
        raise ValueError("no Gemini text models found")
    return entries, blocked
