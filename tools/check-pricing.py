#!/usr/bin/env python3
"""Compares pricing.json with Anthropic's published price tables.

    tools/check-pricing.py              fetch the pricing page and compare
    tools/check-pricing.py page.md      compare with a saved copy of the page

Prints each difference. Exit status: 0 = same, 1 = different, 2 = the page or pricing.json couldn't be read.
Doesn't cover the US-only multiplier or the web search price, which the page gives in prose.
"""
import json
import pathlib
import re
import sys
import urllib.request

PAGE = "https://platform.claude.com/docs/en/about-claude/pricing.md"
FILE = pathlib.Path(__file__).resolve().parent.parent / "pricing.json"
COLUMNS = ["input", "cacheWrite5m", "cacheWrite1h", "cacheRead", "output"]


def stop(message):
    print(f"error: {message}", file=sys.stderr)
    sys.exit(2)


def rows(page, columns):
    """(model name, note in brackets, prices) for each row of the table whose header has these words, in order."""
    out, inside = [], False
    for line in page.splitlines():
        if not line.startswith("|"):
            if inside and out:
                break
            inside = False
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if not cells[0].startswith("Claude "):
            heads = [c.lower() for c in cells[1:]]
            if len(heads) == len(columns) and all(w in h for w, h in zip(columns, heads)):
                inside = True
            continue
        if inside:
            prices = [re.match(r"\$([\d,.]+)", c) for c in cells[1:]]
            if not all(prices):
                stop(f"can't read this row: {line}")
            name, _, note = cells[0].partition("(")
            out.append((name.replace("Claude ", "", 1).strip(), note, [float(p[1].replace(",", "")) for p in prices]))
    return out


def main():
    try:
        if len(sys.argv) > 1:
            page = pathlib.Path(sys.argv[1]).read_text()
        else:
            request = urllib.request.Request(PAGE, headers={"User-Agent": "Clauncher"})
            page = urllib.request.urlopen(request, timeout=30).read().decode()
        ours = {m["name"]: m for m in json.loads(FILE.read_text())["models"]}
    except (OSError, ValueError, KeyError) as e:
        stop(e)

    main_table = rows(page, ["base input", "5m", "1h", "hits", "output"])
    # The fast mode table is the first Input/Output table; the later one is batch prices.
    fast_at = re.search(r"^#+ .*fast mode", page, re.I | re.M)
    fast_table = rows(page[fast_at.start():], ["input", "output"]) if fast_at else []
    if len(main_table) < 5 or not fast_table:
        stop("the page's price tables weren't found; its layout may have changed")

    differences, listed = [], set()

    def compare(label, expected, actual):
        if actual is None or abs(expected - actual) > 1e-9:
            differences.append(f"{label}: page ${expected:g}, pricing.json {'missing' if actual is None else f'${actual:g}'}")

    for name, note, prices in main_table:
        listed.add(name)
        model = ours.get(name)
        if not model:
            differences.append(f"{name}: not in pricing.json; page has " +
                               ", ".join(f"{c} ${p:g}" for c, p in zip(COLUMNS, prices)))
            continue
        over = re.search(r"over ([\d,]+) tokens", note)
        if over:
            long = model.get("longPrompt") or {}
            tokens = int(over[1].replace(",", ""))
            if long.get("overTokens") != tokens:
                differences.append(f"{name} longPrompt.overTokens: page {tokens}, pricing.json {long.get('overTokens')}")
            compare(f"{name} longPrompt.input", prices[0], long.get("input"))
            compare(f"{name} longPrompt.output", prices[4], long.get("output"))
        else:
            for column, price in zip(COLUMNS, prices):
                compare(f"{name} {column}", price, model.get(column))
    for names, _, prices in fast_table:
        for name in re.split(r" and Claude |, Claude ", names):
            fast = ours.get(name, {}).get("fast") or {}
            compare(f"{name} fast.input", prices[0], fast.get("input"))
            compare(f"{name} fast.output", prices[1], fast.get("output"))

    for name in ours.keys() - listed:
        print(f"note: {name} is no longer on the page (keep it: older sessions still use its price)")
    print("\n".join(differences) if differences else f"Same: {len(listed)} models match the pricing page.")
    sys.exit(1 if differences else 0)


main()
