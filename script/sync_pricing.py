#!/usr/bin/env python3
# [INPUT]: Provider-owned pricing pages, models.dev, reviewed tool aliases and the current updates branch.
# [OUTPUT]: Independent standard, tiered and alias feed changes, plus review exceptions.
# [POS]: Only the workflow commits files. The application never uploads usage to this job.
"""Check five first-party price lists and tool aliases. Dry run by default on an updates checkout."""
import argparse
import concurrent.futures
import copy
import datetime as dt
import json
import math
import re
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

from pricing_aliases import plan_aliases
from pricing_google_anthropic import (ANTHROPIC_FETCH_URL, ANTHROPIC_URL, GOOGLE_FETCH_URL,
                                      GOOGLE_URL, anthropic, google)
from pricing_openai import OPENAI_FETCH_URL, OPENAI_URL, openai
from pricing_xai_meta import (META_FETCH_URL, META_RETIRED, META_URL, XAI_FETCH_URL,
                              XAI_URL, XAI_BETA_MODEL, XAI_BETA_DEFERRED, meta, xai)

VENDORS = {
    "openai": (OPENAI_FETCH_URL, OPENAI_URL, openai, "gpt-"),
    "anthropic": (ANTHROPIC_FETCH_URL, ANTHROPIC_URL, anthropic, "claude-"),
    "google": (GOOGLE_FETCH_URL, GOOGLE_URL, google, "gemini-"),
    "xai": (XAI_FETCH_URL, XAI_URL, xai, "grok-"),
    "meta": (META_FETCH_URL, META_URL, meta, "muse-"),
}
FILES = {1: "pricing.json", 2: "pricing-tiers.json"}
ALIAS_FILE = "pricing-aliases.json"
ALIAS_SOURCE = Path(__file__).resolve().parents[1] / "cli" / "tokenory" / "data" / ALIAS_FILE
REFERENCE = "https://models.dev/api.json"
FIELDS = {"input": "input", "output": "output", "cacheRead": "cache_read", "cacheWrite": "cache_write"}
# These are known exceptions at rollout, not family wildcards. Keep retrying them.
# A newly added or previously published model with the same problem must alert.
KNOWN = {
    "claude-opus-4-5", "claude-haiku-4-5", "claude-mythos-5", "claude-mythos-5-1",
    "claude-mythos-5-2", "gemini-4-argon", "gemini-3.8-flash", "gemini-3.6-flash",
    "gemini-omni-1.2-flash", "gemini-3.1-flash-lite", "gemini-nano-banana-3",
    "gemini-nano-banana-2.1", "gemini-3-flash-preview", "gemini-2.5-flash-lite",
}


def fetch(url):
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Tokenory-Pricing/1.0"})
            with urllib.request.urlopen(req, timeout=25) as response:
                final = urllib.parse.urlsplit(response.url)
                if final.scheme != "https" or final.hostname != urllib.parse.urlsplit(url).hostname:
                    raise ValueError("unexpected source redirect")
                data = response.read(16 * 1024 * 1024 + 1)
                if len(data) > 16 * 1024 * 1024:
                    raise ValueError("oversized response")
                return data.decode("utf-8")
        except OSError:
            if attempt == 2:
                raise
            time.sleep(2 ** attempt)


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def positive(n):
    return type(n) in (int, float) and math.isfinite(n) and n > 0


def verify(entry, catalog):
    vendor, model = entry["provider"], entry["model"]
    _, source, _, prefix = VENDORS[vendor]
    require(entry["source"] == source and model.startswith(prefix)
            and re.fullmatch(r"[a-z0-9.-]{1,120}", model), "unrecognized first-party identity")
    require(entry.keys() <= {"provider", "model", "source", "standard", "longContext",
                             "longContextFrom", "fast", "ultrafast", "ultrafastChange"},
            "unknown pricing field")
    ref = catalog.get(vendor, {}).get("models", {}).get(model, {})
    require(ref.get("id") == model and ref.get("cost"), "first-party model missing from comparison catalog")
    cost = ref["cost"]
    require(len(cost.get("tiers", [])) == int("longContext" in entry), "context tier count differs")
    require("longContextFrom" not in entry or "longContext" in entry, "missing long rate")
    if "longContext" in entry:
        boundary = entry.get("longContextFrom", 272001)
        require(type(boundary) is int and 1 < boundary <= 100_000_000, "invalid context threshold")
        tier = cost["tiers"][0]["tier"]
        # The catalog stores a bucket size. The official page determines inclusivity.
        require(tier.get("type") == "context" and tier.get("size") == boundary - (vendor != "xai"),
                "context threshold differs")
    for key in ("standard", "longContext"):
        if key not in entry:
            continue
        prices = entry[key]
        reference = cost if key == "standard" else cost["tiers"][0]
        require({"input", "output", "cacheRead"} <= prices.keys() <= FIELDS.keys(),
                "incomplete rate categories")
        for field, amount in prices.items():
            check = reference.get(FIELDS[field])
            require(positive(amount) and positive(check) and amount == check, f"{key} {field} mismatch")
    for tier in ("fast", "ultrafast"):
        require(tier not in entry or positive(entry[tier]), "invalid speed multiplier")
    if "ultrafastChange" in entry:
        require(vendor == "openai" and model in ("gpt-6.2-astra", "gpt-6.2-sol")
                and entry.get("ultrafast") == 3 and entry["ultrafastChange"] == {
                    "effectiveAt": "2027-03-01T00:00:00-08:00", "multiplier": 6},
                "unverified promotional date")


def read_feeds(directory):
    feeds = {}
    seen = set()
    for version, filename in FILES.items():
        path = directory / filename
        require(not path.is_symlink(), "unexpected feed symlink")
        if version == 2 and not path.exists():
            feeds[version] = dict(schemaVersion=2, revision=0, entries=[])
            continue
        data = json.loads(path.read_bytes())
        require(data["schemaVersion"] == version and type(data["revision"]) is int
                and data["revision"] > 0 and data["entries"], f"invalid {filename}")
        for entry in data["entries"]:
            pair = entry["provider"], entry["model"]
            require(pair not in seen, "duplicate published model")
            seen.add(pair)
        feeds[version] = data
    return feeds


def normalize_promotion(entry, now):
    # A new effectiveAt must precede any scheduled change in a v1 file.
    item = copy.deepcopy(entry)
    change = item.get("ultrafastChange")
    if change and dt.datetime.fromisoformat(change["effectiveAt"].replace("Z", "+00:00")) <= now:
        item["ultrafast"] = change["multiplier"]
        del item["ultrafastChange"]
    return item


def policy(entry):
    # Never discard a speed, cache category, cutoff or context rule on a page change.
    return {k: set(v) if k in ("standard", "longContext") else v for k, v in entry.items()}


def plan(feeds, parsed, catalog, now):
    updated, errors, skipped = {}, [], []
    published = {(r["provider"], r["model"]): (v, r)
                 for v, feed in feeds.items() for r in feed["entries"]}
    changes = {1: {}, 2: {}}
    for vendor, (entries, blocked) in parsed.items():
        seen = set(entries) | set(blocked)
        # Retirement excuses only the documented absence. If the ID appears
        # again it is subject to the same verification as any other model.
        retired = ({model for model, day in META_RETIRED.items()
                    if day <= now.date().isoformat()} - seen) if vendor == "meta" else set()
        require(not entries.keys() & blocked.keys(), "ambiguous selection")
        # Detect launches that move to a new section or stop matching a parser.
        # A comparison catalog can raise an alert but can never supply a price.
        for model, spec in catalog.get(vendor, {}).get("models", {}).items():
            if (spec.get("release_date", "") >= "2026-12-12" and model not in seen and model not in retired
                    and model.startswith(VENDORS[vendor][3])
                    and spec.get("modalities", {}).get("output") == ["text"]
                    and re.fullmatch(r"[a-z0-9.-]{1,120}", model)):
                errors.append(f"{vendor}/{model}: new model not found on official pricing page")
        for provider, model in published:
            if provider == vendor and model not in seen and model not in retired:
                errors.append(f"{vendor}/{model}: missing from official source")
        for model in sorted(seen):
            pair = vendor, model
            try:
                if model in blocked:
                    raise ValueError(blocked[model])
                entry = entries[model]
                require((entry["provider"], entry["model"]) == pair, "identity mismatch")
                verify(entry, catalog)
                version = 2 if "longContextFrom" in entry else 1
                entry = normalize_promotion(entry, now)
                if pair in published:
                    old_version, old = published[pair]
                    require(old_version == version, "context format changed")
                    old = normalize_promotion(old, now)
                    if entry == old:
                        continue
                    require(policy(entry) == policy(old), "published rule or category changed")

                # The shipped app uses a custom Fast policy for this older model.
                if pair not in published and model == "claude-opus-4-8" and "fast" not in entry:
                    skipped.append(f"{vendor}/{model}: retain bundled Fast policy")
                    continue
                changes[version][pair] = entry
            except (KeyError, TypeError, ValueError) as exc:
                known = model in KNOWN and pair not in published and (
                    model in blocked or str(exc) == "first-party model missing from comparison catalog")
                # Defer only the verified, unpublished beta offer. Changed
                # terms, comparison mismatches, and published IDs still alert.
                known = known or (vendor == "xai" and model == XAI_BETA_MODEL
                                  and pair not in published
                                  and blocked.get(model) == XAI_BETA_DEFERRED)
                (skipped if known else errors).append(f"{vendor}/{model}: {exc}")
    for version, rows in changes.items():
        if not rows:
            continue
        old = feeds[version]
        require(old["revision"] < 2**63 - 1, "invalid revision")
        if "effectiveAt" in old:
            effective = dt.datetime.fromisoformat(old["effectiveAt"].replace("Z", "+00:00"))
            require(effective <= now, "existing publication is not yet effective")
        combined = [rows.pop((e["provider"], e["model"]), normalize_promotion(e, now))
                    for e in old["entries"]]
        combined.extend(rows.values())
        result = dict(schemaVersion=version, revision=old["revision"] + 1,
                      effectiveAt=now.isoformat(timespec="seconds"), entries=combined)
        body = (json.dumps(result, indent=2, allow_nan=False) + "\n").encode()
        require(len(body) <= 1024 * 1024, "feed would exceed the worker size limit")
        updated[FILES[version]] = body
    return updated, errors, skipped


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    feeds = read_feeds(args.directory)
    sources, failures = {}, []
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        reference = pool.submit(fetch, REFERENCE)
        jobs = {name: pool.submit(fetch, settings[0]) for name, settings in VENDORS.items()}
        try:
            catalog = json.loads(reference.result())
            require(isinstance(catalog, dict) and catalog, "invalid comparison catalog")
        except (ValueError, OSError) as exc:
            # Aliases can still reference previously verified rates. Never propose
            # a rate change without a successful independent price comparison.
            failures.append(f"comparison catalog: {exc}")
            catalog = None
        for name, job in jobs.items():
            if catalog is None:
                break
            try:
                sources[name] = VENDORS[name][2](job.result())
                require(bool(sources[name][0]), "no usable text rates")
            except (ValueError, OSError, KeyError, IndexError) as exc:
                sources.pop(name, None)
                failures.append(f"{name}: {exc}")
    now = dt.datetime.now(dt.timezone.utc)
    outputs, errors, skipped = plan(feeds, sources, catalog, now)
    # Include prices verified in this run. All changes land in the same commit.
    proposed = [json.loads(outputs[name]) if name in outputs else feeds[version]
                for version, name in FILES.items()]
    providers = {name: (source, prefix) for name, (_, source, _, prefix) in VENDORS.items()}
    try:
        aliases = plan_aliases(ALIAS_SOURCE, args.directory / ALIAS_FILE, proposed, providers, now)
        if aliases is not None:
            outputs[ALIAS_FILE] = aliases
    except (ValueError, OSError, RecursionError) as exc:
        errors.append(f"{ALIAS_FILE}: {exc}")
    for message in skipped:
        print("Deferred:", message)
    for name, body in outputs.items():
        data = json.loads(body)
        if name == ALIAS_FILE:
            print(name, "revision", data["revision"], "mappings:", len(data["entries"]))
        else:
            changed = [e for e in data["entries"] if e not in feeds[data["schemaVersion"]]["entries"]]
            print(name, "revision", data["revision"], "changed:", ", ".join(e["model"] for e in changed))
        if args.write:
            (args.directory / name).write_bytes(body)
    if not outputs:
        print("No verified changes.")
    for message in failures + errors:
        print("Review:", message, file=sys.stderr)
    # Only this explicit result permits publishing independent additions before alerting.
    return 3 if failures or errors else 0


if __name__ == "__main__":
    sys.exit(main())
