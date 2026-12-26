# [INPUT]: Reviewed alias definitions, the last published revision and verified official price rows.
# [OUTPUT]: A new independent alias feed, no change, or an error for manual review.
# [POS]: Publish only explicit tool-scoped mappings. Prices stay in their original feeds.
"""Validate the complete alias snapshot before it can replace the published one."""
import datetime as dt
import json
import re


# Keep in sync with cli/tokenory/src/clients.rs and price_coverage::reference_provider.
CLIENTS = frozenset("""
    amp antigravity antigravity-cli claude cline codebuddy codebuff codex commandcode
    copilot crush cursor devin-cli devin-desktop droid fx gemini goose grok hermes jcode
    junie kilocode kilo kimi kiro micode mux openclaw opencode opencodereview pi qwen
    reasonix roocode trae trae-cli warp workbuddy zcode zed
""".split())
OTHER_PREFIXES = ("deepseek-", "kimi-", "mimo-", "glm-", "minimax-", "mistral-",
                  "devstral-", "swe-2", "composer-")
ID = re.compile(r"[a-z0-9][a-z0-9._-]{0,119}")
TIMESTAMP = re.compile(r"[0-9]{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)", re.ASCII)


def _unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON field")
    return result


def _effective(timestamp, now):
    return (isinstance(timestamp, str) and TIMESTAMP.fullmatch(timestamp)
            and dt.datetime.fromisoformat(timestamp.replace("Z", "+00:00")) <= now)


def _read(path, providers, now):
    if path.is_symlink() or path.stat().st_size > 1024 * 1024:
        raise ValueError("unexpected symlink or oversized alias feed")
    body = path.read_bytes()
    data = json.loads(body.decode("utf-8"), object_pairs_hook=_unique_fields)
    if (not isinstance(data, dict) or data.keys() != {"schemaVersion", "revision", "effectiveAt", "entries"}
            or type(data["schemaVersion"]) is not int or data["schemaVersion"] != 1
            or type(data["revision"]) is not int or not 0 < data["revision"] < 2**63
            or not isinstance(data["entries"], list)):
        raise ValueError("invalid alias feed envelope")
    if not _effective(data["effectiveAt"], now):
        raise ValueError("invalid or future alias effectiveAt")
    aliases = {}
    for index, row in enumerate(data["entries"]):
        if (not isinstance(row, dict) or row.keys() != {"client", "provider", "model", "target"}
                or not all(isinstance(value, str) and ID.fullmatch(value) for value in row.values())):
            raise ValueError(f"invalid alias entry {index}")
        client, provider, model, target = (row[k] for k in ("client", "provider", "model", "target"))
        if client not in CLIENTS or provider not in providers:
            raise ValueError(f"unknown alias client or provider: {client}/{provider}")
        prefix = providers[provider][1]
        if (not target.startswith(prefix) or target == prefix
                or model in {"unknown", "codex-auto-review", "compactor"}
                or model.startswith(OTHER_PREFIXES)
                or (provider != "openai" and model.startswith(("o1-", "o3-", "o4-")))
                or any(model.startswith(prefix) and name != provider
                       for name, (_, prefix) in providers.items())):
            raise ValueError(f"unsupported or cross-provider alias: {provider}/{model} -> {target}")
        key = (client, provider, model)
        if key in aliases:
            raise ValueError(f"duplicate alias: {client}/{provider}/{model}")
        aliases[key] = target
    for (client, provider, model), target in aliases.items():
        if (client, provider, target) in aliases:
            raise ValueError(f"alias chain or cycle: {client}/{provider}/{model} -> {target}")
    return data, aliases, body


def plan_aliases(source, published, feeds, providers, now):
    """Return the reviewed file verbatim. A higher revision can withdraw any mapping."""
    data, aliases, body = _read(source, providers, now)
    old, prior = None, {}
    if published.is_symlink() or published.exists():
        old, prior, _ = _read(published, providers, now)
        if data != old and data["revision"] <= old["revision"]:
            raise ValueError("alias revision must increase for any change")

    rates = {(e["provider"], e["model"]): e.get("source")
             for feed in feeds if _effective(feed.get("effectiveAt"), now) for e in feed["entries"]}
    for key, target in aliases.items():
        client, provider, model = key
        if rates.get((provider, target)) != providers[provider][0]:
            raise ValueError(f"no official price for alias target: {provider}/{target}")
        # An existing alias can become redundant if the model later gets a price.
        # The worker always prefers that exact price over an older mapping.
        if (provider, model) in rates and prior.get(key) != target:
            raise ValueError(f"alias conflicts with official price: {client}/{provider}/{model}")
    return None if data == old else body
