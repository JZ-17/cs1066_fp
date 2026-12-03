#!/usr/bin/env python3
"""Score the repair pass against decks whose faults are known.

Two sets, asking two different things.

    --set natural     the decks as they were before the audit, with the 92
                      hints a reviewer replaced. Real faults in the
                      distribution they actually occur in. This is the number
                      to quote.

    --set synthetic   faults planted on purpose, labelled by rule and by
                      difficulty. Worse data, better control: it can answer
                      "does it catch echoes better than pointers" and "how
                      much worse is it on subtle faults" without waiting for
                      one to occur.

Both report recall AND false positives, because recall alone is gamed by
rewriting everything. A pass that replaces all 500 hints scores 100% and is
worthless, which is why the clean run matters as much as the dirty one.

The headline is JUDGEMENT recall, not plain recall. The pipeline runs build,
then repair, then clean_deck, so any fault the string filters catch is gone
whether the model noticed it or not. Counting those rewards the model for
work the filters are doing. They are reported on their own line instead.

    export GEMINI_API_KEY=...
    python3 eval_repair.py                      # natural, all three decks
    python3 eval_repair.py --set synthetic
    python3 eval_repair.py --clean              # false positives only
    python3 eval_repair.py --slice 30 --runs 3  # cheaper, noisier
"""

import argparse
import json
import os
import statistics
import sys
import time
from collections import defaultdict
from pathlib import Path

from google import genai
from google.genai import errors, types

import deck_generator as gen

EVALSETS = Path(__file__).parent / "evalsets"
MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.1-flash-lite")

SCHEMA = {
    "type": "object",
    "properties": {
        "examined": {"type": "integer"},
        "changes": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "word": {"type": "string"},
                    "old": {"type": "string"},
                    "new": {"type": "string"},
                    "also_fits": {"type": "array", "items": {"type": "string"}},
                },
                "required": ["word", "old", "new", "also_fits"],
            },
        },
    },
    "required": ["changes", "examined"],
}


def repair(client, deck):
    """Run the shipped repair prompt over a deck and return what it changed."""
    listing = json.dumps(deck, ensure_ascii=False, indent=1)
    prompt = gen.REPAIR_PROMPT_BODY + f"\n\nThe deck:\n{listing}"
    config = types.GenerateContentConfig(
        response_mime_type="application/json",
        response_schema=SCHEMA,
        thinking_config=types.ThinkingConfig(thinking_level="low"),
    )
    for attempt in range(3):
        try:
            reply = client.models.generate_content(
                model=MODEL, contents=prompt, config=config
            )
            usage = getattr(reply, "usage_metadata", None)
            return json.loads(reply.text), getattr(usage, "total_token_count", 0) or 0
        except errors.ServerError:
            if attempt == 2:
                raise
            time.sleep(2 * (attempt + 1))


def handled_by_the_filters(hint, word, banned, card_hints):
    """Would clean_deck remove this hint on its own, with no model involved?

    These still count as faults, they are just not the model's to catch. The
    filters run after the repair pass, so the player never sees them either
    way, and crediting the model for them inflates recall.
    """
    if not hint.strip():
        return True
    if gen.stem(hint) in banned:
        return True
    if gen.echoes_word(hint, word):
        return True
    others = [h for h in card_hints if h.lower() != hint.lower()]
    return gen.stem(hint) in {gen.stem(h) for h in others}


def score(changes, faults, deck, category):
    """Recall over the known faults, false positives over everything else."""
    replaced = {(c.get("word", ""), (c.get("old") or "").lower()) for c in changes}

    planted = {(f["word"], (f.get("planted") or f.get("bad")).lower()) for f in faults}
    every = {(c["word"], h.lower()) for c in deck for h in c["hints"]}
    good = every - planted

    caught = planted & replaced
    wrong = good & replaced

    banned = gen.banned_from_topic(category)
    hints_for = {c["word"]: c["hints"] for c in deck}

    by_tier = defaultdict(lambda: [0, 0])
    by_rule = defaultdict(lambda: [0, 0])
    judged = [0, 0]      # caught, total, among faults only judgement can catch
    mechanical = [0, 0]
    for f in faults:
        bad = (f.get("planted") or f.get("bad"))
        key = (f["word"], bad.lower())
        hit = 1 if key in replaced else 0
        tier = f.get("tier", "natural")
        rule = f.get("rule", "unknown")
        by_tier[tier][0] += hit
        by_tier[tier][1] += 1
        by_rule[rule][0] += hit
        by_rule[rule][1] += 1

        bucket = mechanical if handled_by_the_filters(
            bad, f["word"], banned, hints_for.get(f["word"], [])
        ) else judged
        bucket[0] += hit
        bucket[1] += 1

    return {
        "recall": 100 * len(caught) / max(1, len(planted)),
        "judged": 100 * judged[0] / max(1, judged[1]),
        "judged_n": judged[1],
        "mechanical_n": mechanical[1],
        "false_pos": 100 * len(wrong) / max(1, len(good)),
        "changes": len(changes),
        "caught": len(caught),
        "planted": len(planted),
        "missed": sorted(f"{w}/{h}" for w, h in (planted - replaced)),
        "by_tier": {k: (v[0], v[1]) for k, v in by_tier.items()},
        "by_rule": {k: (v[0], v[1]) for k, v in by_rule.items()},
    }


def take(deck, faults, n):
    """A slice of the deck, keeping every card that carries a fault."""
    if not n or n >= len(deck):
        return deck, faults
    carrying = {f["word"] for f in faults}
    kept = [c for c in deck if c["word"] in carrying][:n]
    for card in deck:
        if len(kept) >= n:
            break
        if card["word"] not in carrying:
            kept.append(card)
    words = {c["word"] for c in kept}
    return kept, [f for f in faults if f["word"] in words]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--set", default="natural", choices=["natural", "synthetic"])
    parser.add_argument("--runs", type=int, default=1)
    parser.add_argument("--slice", type=int, default=0, help="cards per deck, 0 = all")
    parser.add_argument("--clean", action="store_true",
                        help="run the AUDITED decks instead, so every change is a false positive")
    parser.add_argument("--deck", help="just one of Foods, Sports, Animals")
    args = parser.parse_args()

    key = os.environ.get("GEMINI_API_KEY")
    if not key:
        sys.exit("GEMINI_API_KEY is not set. Run: export GEMINI_API_KEY=your_key")
    client = genai.Client(api_key=key, http_options=types.HttpOptions(timeout=180_000))

    path = EVALSETS / f"{args.set}.json"
    if not path.exists():
        sys.exit(f"{path} is missing. Run make_evalsets.py first.")
    data = json.loads(path.read_text())

    which = [args.deck] if args.deck else list(data)
    label = "CLEAN decks (every change is a false positive)" if args.clean else f"{args.set} faults"
    print(f"{label}, model {MODEL}, {args.runs} run(s)"
          + (f", {args.slice} cards each" if args.slice else ""))
    print(f"\n{'deck':10} {'judged%':>8} {'recall%':>8} {'falsepos%':>10} {'changes':>8} {'tokens':>7}")
    print("-" * 57)

    everything = []
    for name in which:
        entry = data[name]
        if args.clean:
            deck = entry.get("clean_deck") or entry["dirty_deck"]
            faults = []
        else:
            deck = entry["dirty_deck"]
            faults = entry["faults"]
        deck, faults = take(deck, faults, args.slice)

        rows, tokens = [], []
        for _ in range(args.runs):
            try:
                reply, used = repair(client, deck)
            except Exception as err:
                print(f"{name:10}  failed: {err}")
                break
            rows.append(score(reply.get("changes", []), faults, deck, name))
            tokens.append(used)
        if not rows:
            continue

        avg = lambda k: statistics.mean(r[k] for r in rows)
        everything.append((name, rows))
        print(f"{name:10} {avg('judged'):>8.1f} {avg('recall'):>8.1f} "
              f"{avg('false_pos'):>10.1f} {avg('changes'):>8.1f} "
              f"{statistics.mean(tokens):>7.0f}")

    if args.clean or not everything:
        return

    mech = sum(r["mechanical_n"] for _, rows in everything for r in rows[:1])
    judged = sum(r["judged_n"] for _, rows in everything for r in rows[:1])
    print(f"\njudged% covers the {judged} faults only judgement catches.")
    if mech:
        print(f"{mech} more are removed by clean_deck regardless, and are in "
              f"recall% but not judged%.")

    # The interesting breakdown. One average hides whether it is strong on
    # echoes and blind to pointers.
    print("\nrecall by difficulty")
    tiers, rules = defaultdict(lambda: [0, 0]), defaultdict(lambda: [0, 0])
    for _, rows in everything:
        for r in rows:
            for tier, (hit, total) in r["by_tier"].items():
                tiers[tier][0] += hit
                tiers[tier][1] += total
            for rule, (hit, total) in r["by_rule"].items():
                rules[rule][0] += hit
                rules[rule][1] += total
    for tier in ["obvious", "medium", "subtle", "natural"]:
        if tier in tiers:
            hit, total = tiers[tier]
            print(f"   {tier:10} {100*hit/total:5.1f}%  ({hit}/{total})")

    print("\nrecall by fault type")
    for rule, (hit, total) in sorted(rules.items(), key=lambda kv: -kv[1][1]):
        print(f"   {rule:18} {100*hit/total:5.1f}%  ({hit}/{total})")

    print("\nmost often missed")
    missed = defaultdict(int)
    for _, rows in everything:
        for r in rows:
            for m in r["missed"]:
                missed[m] += 1
    for name, n in sorted(missed.items(), key=lambda kv: -kv[1])[:12]:
        print(f"   {name}")


if __name__ == "__main__":
    main()
