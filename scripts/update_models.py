#!/usr/bin/env python3
"""Check, benchmark, and safely update SpatialHUD's Gemini model cascade.

Writes ONLY to ~/.config/overlay/models.txt (hot-reloaded by SpatialHUD on
every request — zero Swift rebuilds and zero macOS TCC re-adds).

Modes:
  python3 scripts/update_models.py --list-only   # 0 generation quota used
  python3 scripts/update_models.py               # benchmark + dry-run report
  python3 scripts/update_models.py --apply       # benchmark + update models.txt
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

CONFIG_DIR = Path.home() / ".config" / "overlay"
KEY_FILES = [CONFIG_DIR / "gemini_api_key.txt", CONFIG_DIR / "api_key.txt"]
MODELS_FILE = CONFIG_DIR / "models.txt"
BACKUP_FILE = CONFIG_DIR / "models.txt.bak"

DEFAULT_CASCADE = [
    "gemini-3-flash-preview",
    "gemini-3.1-flash-lite",
    "gemini-3.5-flash-lite",
    "gemini-4-hydrogen",
    "gemini-helium",
    "gemini-3.6-flash",
    "gemini-3.8-flash",
]

EXCLUDED_TOKENS = (
    "embedding",
    "tts",
    "image",
    "imagen",
    "veo",
    "lyria",
    "live",
    "audio",
    "transcribe",
    "robotics",
    "computer-use",
    "deep-research",
    "decision",
    "aqa",
    "bison",
    "banana",
    "genie",
    "omni",
    "antigravity",
    "gemma",
    "learnlm",
    "exp",
    "customtools",
)


def load_api_key() -> str:
    env_key = os.environ.get("GEMINI_API_KEY", "").strip()
    if env_key:
        return env_key
    for path in KEY_FILES:
        if path.is_file():
            val = path.read_text(encoding="utf-8").strip()
            if val:
                return val
    sys.exit("ERROR: GEMINI_API_KEY not found in env or ~/.config/overlay/gemini_api_key.txt")


def load_current_cascade() -> list[str]:
    if not MODELS_FILE.is_file():
        return list(DEFAULT_CASCADE)
    models: list[str] = []
    for raw in MODELS_FILE.read_text(encoding="utf-8").splitlines():
        line = raw.split("#", 1)[0].strip()
        if line and line not in models:
            models.append(line)
    return models or list(DEFAULT_CASCADE)


def fetch_available_models(api_key: str) -> list[str]:
    base_url = "https://generativelanguage.googleapis.com/v1beta/models"
    found: list[str] = []
    page_token = ""
    while True:
        params = {"key": api_key, "pageSize": "100"}
        if page_token:
            params["pageToken"] = page_token
        url = f"{base_url}?{urllib.parse.urlencode(params)}"
        with urllib.request.urlopen(url, timeout=10.0) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
        for entry in payload.get("models", []):
            name = entry.get("name", "")
            short = name.removeprefix("models/")
            methods = entry.get("supportedGenerationMethods", [])
            if not short.startswith("gemini-"):
                continue
            if "generateContent" not in methods:
                continue
            low = short.lower()
            if any(tok in low for tok in EXCLUDED_TOKENS):
                continue
            # Skip date-pinned duplicates when the unpinned alias is also returned.
            if re.search(r"-\d{3}$|-\d{2}-\d{2}$|-\d{4}-\d{2}-\d{2}$", low):
                continue
            if short not in found:
                found.append(short)
        page_token = payload.get("nextPageToken", "")
        if not page_token:
            break
    return sorted(found)


def benchmark_model(api_key: str, model: str, timeout_s: float) -> dict:
    url = (
        f"https://generativelanguage.googleapis.com/v1beta/models/"
        f"{model}:streamGenerateContent?key={urllib.parse.quote(api_key)}&alt=sse"
    )
    gen_config: dict = {"maxOutputTokens": 256}
    if model.startswith("gemini-2.5"):
        gen_config["temperature"] = 0.0
        gen_config["thinkingConfig"] = {"thinkingBudget": 0}
    else:
        # Gemini 3+/4: omit temperature, use LOW thinking (matching SpatialHUD.swift).
        gen_config["thinkingConfig"] = {"thinkingLevel": "LOW"}

    body = json.dumps(
        {
            "contents": [{"role": "user", "parts": [{"text": "Reply with only: OK"}]}],
            "generationConfig": gen_config,
        }
    ).encode("utf-8")

    req = urllib.request.Request(
        url,
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )

    t0 = time.monotonic()
    ttft: float | None = None
    chunks: list[str] = []
    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:
            for raw_line in resp:
                line = raw_line.decode("utf-8", errors="ignore").strip()
                if not line.startswith("data:"):
                    continue
                data_str = line[5:].strip()
                if not data_str or data_str == "[DONE]":
                    continue
                try:
                    event = json.loads(data_str)
                except json.JSONDecodeError:
                    continue
                for cand in event.get("candidates", []):
                    for part in cand.get("content", {}).get("parts", []):
                        if part.get("thought") is True:
                            continue
                        txt = part.get("text", "")
                        if txt:
                            if ttft is None:
                                ttft = time.monotonic() - t0
                            chunks.append(txt)
        total = time.monotonic() - t0
        reply = "".join(chunks).strip()
        if not reply:
            return {"model": model, "status": "EMPTY", "ttft": None, "total": total, "note": "No non-thought text"}
        return {"model": model, "status": "OK", "ttft": ttft, "total": total, "note": reply[:24]}
    except urllib.error.HTTPError as exc:
        total = time.monotonic() - t0
        err_text = exc.read().decode("utf-8", errors="ignore")
        low = err_text.lower()
        if exc.code == 429 and "limit: 0" in low:
            note = "Paid-only (limit: 0)"
            status = "PAID_ONLY"
        elif exc.code == 429:
            note = "Temp rate-limit (429)"
            status = "RATE_LIMITED"
        else:
            note = re.sub(r"\s+", " ", err_text)[:70]
            status = f"HTTP_{exc.code}"
        return {"model": model, "status": status, "ttft": None, "total": total, "note": note}
    except Exception as exc:  # noqa: BLE001
        total = time.monotonic() - t0
        return {"model": model, "status": "TIMEOUT/ERR", "ttft": None, "total": total, "note": str(exc)[:70]}


def is_lite_model(model: str) -> bool:
    return "lite" in model.lower()


def is_duplicate_alias(model: str, pool: set[str]) -> bool:
    if model in ("gemini-flash-lite-latest", "gemini-flash-latest", "gemini-pro-latest"):
        return True
    if model.endswith("-preview"):
        base = model.removesuffix("-preview")
        if base in pool:
            return True
    return False


def build_proposed_cascade(
    current: list[str],
    results: list[dict],
    max_ttft: float,
    max_models: int,
) -> list[str]:
    by_model = {r["model"]: r for r in results}
    pool = set(by_model.keys())
    fast_current: list[str] = []
    slow_or_temp_current: list[str] = []

    # 1. Existing proven models:
    #    - OK within budget -> stay near the top in existing priority order.
    #    - Temp 429 / 503 / timeout -> KEEP at the bottom (never drop on a transient hiccup).
    #    - HTTP_404 / HTTP_400 / PAID_ONLY -> DROP (retired or unusable on Free Tier).
    for m in current:
        r = by_model.get(m)
        if not r:
            continue
        if r["status"] == "OK" and (r["ttft"] or 99) <= max_ttft:
            fast_current.append(m)
        elif r["status"] in ("OK", "RATE_LIMITED", "HTTP_503", "TIMEOUT/ERR", "EMPTY"):
            slow_or_temp_current.append(m)

    # 2. Brand-new fast OK models (excluding redundant aliases).
    new_ok = [
        r
        for r in results
        if r["model"] not in fast_current
        and r["model"] not in slow_or_temp_current
        and r["status"] == "OK"
        and (r["ttft"] or 99) <= max_ttft
        and not is_duplicate_alias(r["model"], pool)
    ]
    new_ok.sort(key=lambda r: (is_lite_model(r["model"]), r["ttft"] if r["ttft"] is not None else 99.0, r["total"]))

    # Always keep full/frontier models ahead of -lite models (preserving fast -> new -> temp-retry order per tier).
    fast_full = [m for m in fast_current if not is_lite_model(m)]
    fast_lite = [m for m in fast_current if is_lite_model(m)]
    new_full = [r["model"] for r in new_ok if not is_lite_model(r["model"])]
    new_lite = [r["model"] for r in new_ok if is_lite_model(r["model"])]
    temp_full = [m for m in slow_or_temp_current if not is_lite_model(m)]
    temp_lite = [m for m in slow_or_temp_current if is_lite_model(m)]

    merged = fast_full + new_full + temp_full + fast_lite + new_lite + temp_lite
    return merged[:max_models]


def write_models_file(models: list[str]) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    if MODELS_FILE.is_file():
        shutil.copy2(MODELS_FILE, BACKUP_FILE)
        os.chmod(BACKUP_FILE, 0o600)
    header = (
        "# SpatialHUD Gemini model cascade (hot-reloaded per request; no rebuild needed)\n"
        f"# Updated: {time.strftime('%Y-%m-%d %H:%M:%S')}\n"
    )
    tmp_path = MODELS_FILE.with_suffix(".tmp")
    tmp_path.write_text(header + "\n".join(models) + "\n", encoding="utf-8")
    os.chmod(tmp_path, 0o600)
    tmp_path.replace(MODELS_FILE)


def main() -> None:
    parser = argparse.ArgumentParser(description="Check & safely update SpatialHUD's Gemini cascade.")
    parser.add_argument("--list-only", action="store_true", help="List available models without burning generation quota.")
    parser.add_argument("--apply", action="store_true", help="Write verified cascade to ~/.config/overlay/models.txt.")
    parser.add_argument("--timeout", type=float, default=5.0, help="Per-model SSE timeout in seconds (default: 5.0).")
    parser.add_argument("--max-ttft", type=float, default=4.5, help="Max TTFT seconds for inclusion (default: 4.5).")
    parser.add_argument("--max-models", type=int, default=8, help="Max models in cascade (default: 8).")
    args = parser.parse_args()

    api_key = load_api_key()
    current = load_current_cascade()
    available = fetch_available_models(api_key)

    new_models = [m for m in available if m not in current]
    missing_models = [m for m in current if m not in available]

    print(f"Current cascade ({len(current)}): {', '.join(current)}")
    print(f"API text-out candidates ({len(available)}): {', '.join(available)}")
    print(f"New candidates ({len(new_models)}): {', '.join(new_models) if new_models else '(none)'}")
    print(f"Missing from API ({len(missing_models)}): {', '.join(missing_models) if missing_models else '(none)'}")

    if args.list_only:
        return

    # Test current models + any newly discovered candidates (deduped).
    to_test = list(dict.fromkeys(current + new_models))
    print(f"\nBenchmarking {len(to_test)} model(s) (timeout={args.timeout:.1f}s, prompt='OK')...")
    results: list[dict] = []
    for model in to_test:
        res = benchmark_model(api_key, model, timeout_s=args.timeout)
        results.append(res)
        ttft_str = f"{res['ttft']:.2f}s" if res["ttft"] is not None else "  -  "
        print(f"  {model:<28} {res['status']:<12} TTFT={ttft_str}  total={res['total']:.2f}s  {res['note']}")

    proposed = build_proposed_cascade(current, results, max_ttft=args.max_ttft, max_models=args.max_models)
    print(f"\nProposed cascade ({len(proposed)}): {', '.join(proposed)}")

    if not args.apply:
        print("Dry run only — pass --apply to write ~/.config/overlay/models.txt.")
        return

    if len(proposed) < 2:
        sys.exit("SAFETY ABORT: fewer than 2 working/viable models left — keeping existing cascade unchanged.")

    if proposed == current and MODELS_FILE.is_file():
        print("No changes needed — models.txt is already up to date.")
        print(f"SUMMARY: Up to date ({len(proposed)} models)")
        return

    added = [m for m in proposed if m not in current]
    removed = [m for m in current if m not in proposed]
    write_models_file(proposed)
    print(f"Applied updated cascade to {MODELS_FILE} (backup: {BACKUP_FILE if BACKUP_FILE.is_file() else 'none'}).")
    print("SpatialHUD picks this up automatically on the next Opt + Return — no rebuild required.")
    parts = [f"{len(proposed)} models"]
    if added:
        parts.append(f"+{len(added)} new")
    if removed:
        parts.append(f"-{len(removed)} retired")
    if not added and not removed:
        parts.append("reordered by speed")
    print("SUMMARY: " + ", ".join(parts))


if __name__ == "__main__":
    main()
