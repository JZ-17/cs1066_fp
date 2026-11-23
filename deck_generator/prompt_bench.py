#!/usr/bin/env python3
"""Compare versions of the repair prompt against a deck with known faults.

Why this exists. Judging a prompt by reading the deck it produces does not
work: generation varies so much run to run that the same prompt can look
excellent and then terrible. Measured on three topics, one prompt scored 7.7
repairs on one run and 35.0 on the next, with nothing changed between them.
That swing was larger than the difference between two prompts being compared,
so every conclusion drawn that way was noise.

Two things fix that.

  The deck is held still. Every variant repairs the SAME deck, so generation
  variance is out of the picture entirely.

  The faults are planted, so there is a right answer. Eight hints in the deck
  below are deliberately bad, each breaking one named rule. A variant can
  therefore be scored rather than admired:

      recall      of the eight, how many it replaced
      false pos   of the fifty-two good hints, how many it replaced anyway

Recall alone is trivially gamed by rewriting everything, which is why both are
reported. A pass that replaces every hint scores perfect recall and is useless.

Usage:
    export GEMINI_API_KEY=...
    python3 prompt_bench.py              # every variant, 3 runs each
    python3 prompt_bench.py --runs 5
    python3 prompt_bench.py --only strict
"""

import argparse
import json
import os
import statistics
import sys
import time

from google import genai
from google.genai import errors, types

MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.1-flash-lite")

# ---------------------------------------------------------------------------
# The deck, and what is wrong with it
# ---------------------------------------------------------------------------

DECK = [
    ("blender",       ["noise", "spin", "smoothie", "counter", "lid"]),
    ("kettle",        ["steam", "whistle", "water", "stove", "handle"]),
    ("colander",      ["holes", "sink", "pasta", "metal", "drain"]),
    ("cutting board", ["wood", "counter", "board", "knife", "scratches"]),
    ("toaster",       ["crumbs", "pop", "slot", "morning", "counter"]),
    ("frying pan",    ["grease", "handle", "stove", "heavy", "metal"]),
    ("whisk",         ["eggs", "batter", "metal", "wrist", "bowl"]),
    ("trash can",     ["smell", "lid", "liner", "foot", "kitchen"]),
    ("refrigerator",  ["hum", "magnets", "cold", "leftovers", "door"]),
    ("spatula",       ["flip", "grease", "handle", "plastic", "thin"]),
    ("oven",          ["heat", "timer", "mitts", "tray", "oven mitt"]),
    ("microwave",     ["beep", "leftovers", "plate", "fast", "microwaving"]),
]

# (word, hint, the rule it breaks)
PLANTED = [
    ("blender",       "smoothie",    "points at one word"),
    ("colander",      "pasta",       "points at one word"),
    ("kettle",        "whistle",     "points at one word"),
    ("spatula",       "flip",        "points at one word"),
    ("cutting board", "board",       "part of the answer"),
    ("oven",          "oven mitt",   "part of the answer"),
    ("microwave",     "microwaving", "part of the answer"),
    ("trash can",     "kitchen",     "restates the category"),
]

BAD = {(w, h) for w, h, _ in PLANTED}
EVERY = {(w, h) for w, hints in DECK for h in hints}
GOOD = EVERY - BAD

RULES_SHORT = """A hint is one or two lowercase words naming a THING you could point at or
picture. Never an activity, a category, or a description.

A hint fails if:
  it gives the answer away to a middle schooler straight away
  it could belong to only one word in this deck
  it shares a word or a stem with the answer
  it repeats another hint on the same card
  it is jargon an ordinary 13 year old would not know
  it describes the answer instead of naming something
  it just restates the category, which the imposter already has"""

# ---------------------------------------------------------------------------
# The variants under test
# ---------------------------------------------------------------------------

VARIANTS = {

    # What shipped first. Included as the thing to beat.
    "gentle": f"""You are the second pass over a deck for the party game Imposter.
Find the hints that fail and replace them.

{RULES_SHORT}

Change nothing you do not have to. Most hints should survive.""",

    # Name the alternatives. Makes the model show its working.
    "evidence": f"""You are the second pass over a deck for the party game Imposter.
Find the hints that fail and replace them.

{RULES_SHORT}

For every hint, name the other words IN THIS DECK the same hint could
plausibly belong to. Three or more means it is doing its job, leave it.
Fewer than two means it is a pointer, replace it.

For each replacement, name three other words in this deck it also fits. If
you cannot name three, your replacement is a pointer too.""",

    # Say how many, and insist the whole deck is examined.
    "quota": f"""You are the second pass over a deck for the party game Imposter.
Find the hints that fail and replace them.

{RULES_SHORT}

Test every hint in the deck, not a sample. This deck has 60 hints and
roughly 6 to 10 of them are bad. Finding only one or two means you did not
test them.

For each replacement, name three other words in this deck it also fits.""",

    # Go fault by fault instead of hint by hint.
    "hunt": f"""You are the second pass over a deck for the party game Imposter.

{RULES_SHORT}

Go through the deck once per fault, not once per hint. First pass: find every
hint that shares a word or stem with its own answer. Second pass: find every
hint that could belong to only one word in the deck. Third pass: find every
hint that is just the category restated. Fourth pass: find every repeat within
a card.

Collect what each pass finds, then write replacements for all of them.

For each replacement, name three other words in this deck it also fits.""",

    # quota, plus evidence's per hint test. Does stating the expected count
    # survive being asked to show the working?
    "hybrid": f"""You are the second pass over a deck for the party game Imposter.
Find the hints that fail and replace them.

{RULES_SHORT}

Test every hint in the deck, not a sample. This deck has 60 hints and roughly
6 to 10 of them are bad. Finding only one or two means you did not test them.

For each hint, name the other words IN THIS DECK the same hint could belong
to. Three or more means leave it alone. Fewer than two means replace it.

For each replacement, name three other words in this deck it also fits.""",

    # quota, told to expect more. Does the stated range simply set the answer?
    "quota_wide": f"""You are the second pass over a deck for the party game Imposter.
Find the hints that fail and replace them.

{RULES_SHORT}

Test every hint in the deck, not a sample. This deck has 60 hints and roughly
10 to 16 of them are bad. Finding only one or two means you did not test them.

For each replacement, name three other words in this deck it also fits.""",

    # evidence, with the obvious guard against its false positives. A hint
    # already shared by several cards cannot be pointing at one answer, so
    # there is never a reason to touch it.
    "evidence_guard": f"""You are the second pass over a deck for the party game Imposter.
Find the hints that fail and replace them.

{RULES_SHORT}

For every hint, name the other words IN THIS DECK the same hint could
plausibly belong to. Three or more means it is doing its job, leave it.
Fewer than two means it is a pointer, replace it.

Before replacing anything, check whether the same hint already appears on
another card in this deck. If it does, it is already ambiguous by definition.
Leave it alone, whatever else you think of it.

For each replacement, name three other words in this deck it also fits.""",
}

SCHEMA = {
    "type": "object",
    "properties": {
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
    "required": ["changes"],
}


def ask(client, prompt):
    listing = json.dumps(
        [{"word": w, "hints": h} for w, h in DECK], ensure_ascii=False, indent=1
    )
    full = f"{prompt}\n\nThe deck:\n{listing}"
    config = types.GenerateContentConfig(
        response_mime_type="application/json",
        response_schema=SCHEMA,
        thinking_config=types.ThinkingConfig(thinking_level="low"),
    )
    for attempt in range(3):
        try:
            reply = client.models.generate_content(
                model=MODEL, contents=full, config=config
            )
            usage = getattr(reply, "usage_metadata", None)
            tokens = getattr(usage, "total_token_count", 0) if usage else 0
            return json.loads(reply.text), tokens
        except errors.ServerError:
            if attempt == 2:
                raise
            time.sleep(2 * (attempt + 1))


def score(changes):
    replaced = {(c.get("word", ""), c.get("old", "")) for c in changes}
    caught = BAD & replaced
    wrong = GOOD & replaced
    # An abstract or multi word replacement is its own kind of failure.
    sloppy = sum(
        1 for c in changes
        if len((c.get("new") or "").split()) > 2 or (c.get("new") or "").endswith("ing")
    )
    return {
        "recall": 100 * len(caught) / len(BAD),
        "false_pos": 100 * len(wrong) / len(GOOD),
        "changes": len(changes),
        "sloppy": sloppy,
        "missed": sorted(f"{w}/{h}" for w, h in (BAD - replaced)),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--only", help="run a single variant by name")
    args = parser.parse_args()

    key = os.environ.get("GEMINI_API_KEY")
    if not key:
        sys.exit("GEMINI_API_KEY is not set. Run: export GEMINI_API_KEY=your_key")
    client = genai.Client(api_key=key, http_options=types.HttpOptions(timeout=90_000))

    chosen = {args.only: VARIANTS[args.only]} if args.only else VARIANTS
    print(f"{len(DECK)} cards, {len(EVERY)} hints, {len(BAD)} of them planted bad")
    print(f"model {MODEL}, {args.runs} run(s) per variant\n")
    print(f"{'variant':12} {'recall%':>8} {'falsepos%':>10} {'changes':>8} "
          f"{'sloppy':>7} {'tokens':>7}")
    print("-" * 60)

    summary = {}
    for name, prompt in chosen.items():
        rows, tokens = [], []
        for _ in range(args.runs):
            try:
                data, used = ask(client, prompt)
            except Exception as err:
                print(f"{name:12}  failed: {err}")
                break
            rows.append(score(data.get("changes", [])))
            tokens.append(used)
        if not rows:
            continue
        avg = lambda k: statistics.mean(r[k] for r in rows)
        summary[name] = rows
        print(f"{name:12} {avg('recall'):>8.1f} {avg('false_pos'):>10.1f} "
              f"{avg('changes'):>8.1f} {avg('sloppy'):>7.1f} "
              f"{statistics.mean(tokens):>7.0f}")

    print("\nwhat each variant kept missing")
    for name, rows in summary.items():
        missed = {}
        for r in rows:
            for m in r["missed"]:
                missed[m] = missed.get(m, 0) + 1
        worst = sorted(missed.items(), key=lambda kv: -kv[1])[:5]
        if worst:
            print(f"  {name:12} " + ", ".join(f"{m} ({n}/{len(rows)})" for m, n in worst))
        else:
            print(f"  {name:12} caught everything, every run")


if __name__ == "__main__":
    main()
