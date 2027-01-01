# [INPUT]: Official xAI and Meta pricing documentation in Markdown.
# [OUTPUT]: Text-token price entries (not media rates) and models needing investigation.
# [POS]: Parse explicit prices, context boundaries and reviewed promotion deferrals.
"""Parse vendor-owned price pages. The caller verifies model identities independently."""
import re
from decimal import Decimal

XAI_URL = "https://docs.grok.com/developers/models"
XAI_FETCH_URL = XAI_URL + ".md"
XAI_BETA_MODEL = "grok-5-beta"
XAI_BETA_DEFERRED = "restricted beta promotional price"
META_URL = "https://dev.meta.ai/docs/pricing-rate-limits"
META_FETCH_URL = META_URL + ".md"
# Meta retired exactly these pay-as-you-go IDs on this date; the separate
# Muse Code subscription mode and the Standard model IDs are not retired.
META_RETIRED = {
    "muse-spark-1.2-contributor": "2026-12-16",
    "muse-spark-1.3-contributor": "2026-12-16",
}
_META_STANDARD = ["standard mode (per 1m tokens)"]
_ID = r"[a-z0-9][a-z0-9.-]*"
_AMOUNT = re.compile(r"^\$([0-9]+(?:\.[0-9]+)?)$")
_PROMO_AMOUNT = re.compile(r"^\$([0-9]+(?:\.[0-9]+)?) \(list price \$([0-9]+(?:\.[0-9]+)?)\)$")


def _half_price(value):
    match = _PROMO_AMOUNT.fullmatch(value.strip())
    if not match:
        raise ValueError("unexpected xAI beta price")
    discount, full = map(Decimal, match.groups())
    if not (discount > 0 and discount * 2 == full):
        raise ValueError("unexpected xAI beta discount")


def _rate(value):
    match = _AMOUNT.fullmatch(value.strip())
    if not match:
        raise ValueError("expected a single positive USD price")
    amount = Decimal(match.group(1))
    if amount <= 0:
        raise ValueError("zero or negative rate requires investigation")
    return float(amount)


def _section(text, title):
    match = re.search(r"(?im)^#{2,3}\s+" + re.escape(title) + r"\s*$", text)
    if not match:
        raise ValueError("missing section " + title)
    end = re.search(r"(?m)^#{1,3}\s+", text[match.end():])
    return text[match.end():match.end() + end.start()] if end else text[match.end():]


def _tables(text):
    lines = text.splitlines()
    for index, line in enumerate(lines):
        if not line.strip().startswith("|") or index + 1 >= len(lines):
            continue
        if not re.fullmatch(r"[\s|:\-]+", lines[index + 1]) or "-" not in lines[index + 1]:
            continue
        header = [cell.strip().lower() for cell in line.strip().strip("|").split("|")]
        rows = []
        for row in lines[index + 2:]:
            if not row.strip().startswith("|"):
                break
            fields = [cell.strip() for cell in row.strip().strip("|").split("|")]
            if len(fields) != len(header):
                raise ValueError("invalid table row")
            rows.append(fields)
        if not rows:
            raise ValueError("empty table")
        yield header, rows


def _entry(provider, model, source, prices):
    return {"provider": provider, "model": model, "source": source, "standard": prices}


def xai(text):
    section = _section(text, "Text API Pricing")
    expected = ["model", "context", "input / 1m tokens", "cached input / 1m tokens", "output / 1m tokens"]
    tables = list(_tables(section))
    if len(tables) != 1 or tables[0][0] != expected:
        raise ValueError("unexpected xAI text pricing table")
    # This sentence establishes both the units and application to the full request.
    if not re.search(r"prices shown per million tokens.*?prompt reaches the listed token threshold.*?all tokens in the request", section, re.I | re.S):
        raise ValueError("missing xAI context pricing policy")
    grouped, beta_tiers = {}, {}
    for model_cell, _context, input_cell, cached_cell, output_cell in tables[0][1]:
        # The beta is limited-access and mixes discounted and list prices.
        # Recognize this specific documented offer without using either rate.
        beta = re.fullmatch(re.escape(XAI_BETA_MODEL) + r" \(Beta\) \((<|≥)\s*(\d+)[kK]\s+prompt tokens\)", model_cell)
        if beta:
            operator, threshold = beta.groups()
            if operator in beta_tiers:
                raise ValueError("duplicate xAI beta price tier")
            for value in (input_cell, cached_cell, output_cell):
                _half_price(value)
            beta_tiers[operator] = int(threshold) * 1000
            continue
        m = re.fullmatch(r"(" + _ID + r")(?:\s*\((<|≥)\s*(\d+)([kK])\s+prompt tokens\))?", model_cell)
        if not m:
            raise ValueError("unsupported xAI model or tier")
        model, operator, threshold, _unit = m.groups()
        if not model.startswith("grok-"):
            raise ValueError("unexpected text model")
        key = operator or "flat"
        if key in grouped.setdefault(model, {}):
            raise ValueError("duplicate xAI price tier")
        grouped[model][key] = (_rate(input_cell), _rate(cached_cell), _rate(output_cell),
                               int(threshold) * 1000 if threshold else None)
    entries, blocked = {}, {}
    if beta_tiers:
        if (set(beta_tiers) != {"<", "≥"} or beta_tiers["<"] != beta_tiers["≥"]
                or XAI_BETA_MODEL in grouped):
            raise ValueError("incomplete or mixed xAI beta pricing")
        if not re.search(r"`" + re.escape(XAI_BETA_MODEL)
                         + r"`\): Promotional pricing: 50% off list price during the beta; discounted rates shown",
                         section, re.I):
            raise ValueError("missing xAI beta promotion policy")
        blocked[XAI_BETA_MODEL] = XAI_BETA_DEFERRED
    for model, tiers in grouped.items():
        # A scheduled offer needs a start/end representation. Never bake its
        # current rate into a timeless entry.
        lines = [line for line in section.splitlines() if not line.strip().startswith("|")]
        if any(model in line and re.search(r"\b(?:free|until|through|starting|effective|expires|after|promotional|discounted|during the beta)\b", line, re.I)
               for line in lines):
            blocked[model] = "temporary or scheduled price"
            continue
        def rates(tier):
            return {"input": tier[0], "cacheRead": tier[1], "output": tier[2]}
        if set(tiers) == {"flat"}:
            entries[model] = _entry("xai", model, XAI_URL, rates(tiers["flat"]))
        elif set(tiers) == {"<", "≥"} and tiers["<"][3] == tiers["≥"][3]:
            entry = _entry("xai", model, XAI_URL, rates(tiers["<"]))
            entry["longContext"] = rates(tiers["≥"])
            entry["longContextFrom"] = tiers["≥"][3]
            entries[model] = entry
        else:
            blocked[model] = "incomplete or mismatched context tiers"
    if not grouped:
        raise ValueError("empty xAI text pricing")
    return entries, blocked


def _usage_table(header, rows):
    if header[0] != "usage" or len(header) < 2:
        raise ValueError("missing usage header")
    result = {}
    for row in rows:
        name = row[0].lower()
        if name in result or name not in ("input", "output", "cached input"):
            raise ValueError("unexpected or duplicate usage category")
        result[name] = row[1:]
    if set(result) != {"input", "output", "cached input"}:
        raise ValueError("incomplete token prices")
    return result


def _column(table, index):
    return {"input": _rate(table["input"][index]), "output": _rate(table["output"][index]),
            "cacheRead": _rate(table["cached input"][index])}


def meta(text):
    match = re.search(r"(?im)^##\s+Model pricing\s*$", text)
    if not match:
        raise ValueError("missing Muse model pricing")
    end = re.search(r"(?m)^##\s+", text[match.end():])
    section = text[match.end():match.end() + end.start()] if end else text[match.end():]
    names = list(re.finditer(r"(?im)^###[ \t]+([^\r\n]+)", section))
    if not names:
        raise ValueError("missing Muse model sections")
    entries, blocked = {}, {}
    for index, heading in enumerate(names):
        # Bound a family at *any* sibling heading, not just another Muse
        # family. Video has a Usage table too, but its unit is seconds.
        name = heading.group(1).strip().lower()
        heading_match = re.fullmatch(r"muse ([a-z]+)", name)
        if not heading_match or name in ("muse image", "muse video"):
            continue
        family = heading_match.group(1)
        family_text = section[heading.end():names[index + 1].start() if index + 1 < len(names) else len(section)]
        # Later headings contain image/audio prices, so only process sections which
        # declare token-priced model IDs in their opening prose.
        lead = family_text.split("|", 1)[0]
        ids = set(re.findall(r"`(muse-" + re.escape(family) + r"-" + _ID + r")`", lead))
        if not ids:
            if family in ("wonder", "spark", "ember"):
                raise ValueError("missing Muse model IDs")
            continue
        if set(ids) & (set(entries) | set(blocked)):
            raise ValueError("duplicate Muse model ID")
        tables = list(_tables(family_text))
        if not tables:
            raise ValueError("missing Muse price table")
        # Multiple tables identify model-specific tariffs. Associate each table
        # only with an immediately preceding model ID, never by position.
        if len(tables) > 1:
            boundaries = list(re.finditer(r"(?m)^\|\s*Usage\s*\|", family_text))
            if len(boundaries) != len(tables):
                raise ValueError("ambiguous Muse model tables")
            previous = 0
            assigned = set()
            for table_index, (header, rows) in enumerate(tables):
                before = family_text[previous:boundaries[table_index].start()]
                previous = boundaries[table_index].start() + 1
                matches = re.findall(r"`(muse-" + re.escape(family) + r"-" + _ID + r")`", before)
                if not matches:
                    raise ValueError("Muse model table has no model identity")
                model = matches[-1]
                if model in assigned or model not in ids:
                    raise ValueError("ambiguous Muse model table")
                assigned.add(model)
                table = _usage_table(header, rows)
                if "free" in before.lower() or re.search(r"\b(?:until|through|starting|effective|after)\b", before, re.I):
                    blocked[model] = "temporary or scheduled price"
                elif header[1:] == ["up to 200k input tokens (per 1m tokens)", "over 200k input tokens (per 1m tokens)"]:
                    if (not re.search(r"up to 200k.*?more.*?full", before, re.I | re.S)
                            or not re.search(r"input tokens.*?cached tokens included", before, re.I | re.S)):
                        blocked[model] = "long-context boundary or application unclear"
                        continue
                    entry = _entry("meta", model, META_URL, _column(table, 0))
                    entry["longContext"] = _column(table, 1)
                    entry["longContextFrom"] = 200001
                    entries[model] = entry
                elif header[1:] == _META_STANDARD:
                    display = re.escape(model.removeprefix("muse-").replace("-", " "))
                    flat = re.search(r"(?i)\bMuse " + display
                                     + r" has no long-context rates: it charges the same rate at any context length\.",
                                     lead)
                    if flat and not model.endswith("-contributor"):
                        entries[model] = _entry("meta", model, META_URL, _column(table, 0))
                    else:
                        blocked[model] = "model-specific context policy requires review"
                else:
                    blocked[model] = "unsupported price table"
            for model in ids - assigned:
                blocked[model] = "missing model-specific price table"
            continue
        header, rows = tables[0]
        table = _usage_table(header, rows)
        standard_only = header[1:] == _META_STANDARD
        if not standard_only and header[1:] != ["contributor mode (per 1m tokens)", *_META_STANDARD]:
            for model in ids:
                blocked[model] = "unsupported pricing modes"
            continue
        # The vendor explicitly describes the standard and contributor ID sets.
        declaration = re.search(r"(?is)models?:\s*(.*?)(?:\n\s*\n|\Z)", lead)
        declaration = declaration.group(1) if declaration else ""
        for model in ids:
            escaped = re.escape("`" + model + "`")
            if standard_only:
                known = not model.endswith("-contributor") and (
                    re.search(escaped + r".*?in Standard mode", declaration.split(";")[0], re.I | re.S)
                    or (len(ids) == 1 and re.fullmatch(escaped + r"\s*\.", declaration.strip(), re.I)))
                column = 0
            elif model.endswith("-contributor"):
                known = re.search(escaped + r".*?in Contributor mode", declaration, re.I | re.S)
                column = 0
            else:
                known = re.search(escaped + r".*?in Standard mode", declaration.split(";")[0], re.I | re.S)
                if not known and len(ids) == 1 and re.fullmatch(escaped + r"\s*\.", declaration.strip(), re.I):
                    known = all(row[0].lower() in ("input", "output", "cached input")
                                and row[1].lower() == "not available" for row in rows)
                column = 1
            if not known:
                blocked[model] = "model pricing mode is unclear"
                continue
            if standard_only and re.search(r"\b(?:free|until|through|starting|effective|after)\b", lead, re.I):
                blocked[model] = "temporary or scheduled price"
                continue
            # Require the official page's same-rate statement for each family.
            if not re.search(r"no long-context premium on[^\n]*\bmuse\s+" + re.escape(family) + r"\b", text, re.I):
                blocked[model] = "context pricing policy missing"
                continue
            try:
                entries[model] = _entry("meta", model, META_URL, _column(table, column))
            except ValueError as exc:
                blocked[model] = str(exc)
    if not entries and not blocked:
        raise ValueError("no Muse text models")
    return entries, blocked
