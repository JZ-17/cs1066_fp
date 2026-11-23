#!/usr/bin/env python3
"""Build decks with known faults in them, for scoring the repair pass.

Two sets, for two different questions.

NATURAL (built by extract, not here): the decks as they were before the audit,
paired with the 92 hints a reviewer replaced. Real faults, real decks, in the
distribution they actually occur in. This is the honest headline number.

SYNTHETIC (built here): faults planted into the audited decks, a known number
of each kind, at three difficulty tiers. Planting is worse than natural data
in every way except control: it is the only way to ask "does it catch
part-of-answer faults better than pointers" without waiting for one to happen,
and the only way to vary difficulty on purpose.

The tiers matter more than the count. A benchmark made only of textbook
faults reports 95% and teaches nothing, because the faults a generator
actually produces are the borderline ones. Each planted fault is labelled
obvious, medium or subtle, so recall can be read per tier rather than as one
flattering average.

    python3 make_evalsets.py
"""

import json
import random
import re
from pathlib import Path

APP = Path(__file__).parent.parent / "imposter_app" / "Imposter"
OUT = Path(__file__).parent / "evalsets"
DECKS = {"Foods": "DeckFoods", "Sports": "DeckSports", "Animals": "DeckAnimals"}

CARD = re.compile(r'Card\(\s*word:\s*"((?:[^"\\]|\\.)*)"\s*,\s*hints:\s*\[([^\]]*)\]', re.DOTALL)
HINT = re.compile(r'"((?:[^"\\]|\\.)*)"')

# Planted faults, by rule and by how hard they should be to spot.
#
# "obvious" is a fault anyone would catch and exists to prove the evaluator is
# awake. "subtle" is the interesting column: these are the ones a generator
# really produces and a careless pass really misses.

PART_OF_ANSWER = {
    # word -> (planted hint, tier). Each shares a word or stem with its answer.
    "obvious": lambda word: word.split()[-1].lower(),          # "board" for Cutting Board
    "medium": lambda word: word.lower().replace(" ", "") + "s",  # a plural of the whole word
    "subtle": lambda word: word.split()[0].lower(),             # the first word only
}

TOO_GENERAL = {
    "Foods": [("food", "obvious"), ("meal", "medium"), ("tasty", "subtle")],
    "Sports": [("sport", "obvious"), ("game", "medium"), ("athlete", "subtle")],
    "Animals": [("animal", "obvious"), ("creature", "medium"), ("wild", "subtle")],
}

# Famous single-referent pointers. Written by hand because the whole point is
# that no rule generates them: they are cultural, not structural.
POINTERS = {
    "Foods": [
        ("Pizza", "pepperoni", "obvious"), ("Sushi", "wasabi", "obvious"),
        ("Taco", "tuesday", "obvious"), ("Spaghetti", "meatball", "medium"),
        ("Popcorn", "kernel", "medium"), ("Pancake", "syrup", "medium"),
        ("Bagel", "schmear", "subtle"), ("Pho", "broth", "subtle"),
    ],
    "Sports": [
        ("Soccer", "messi", "obvious"), ("Basketball", "dribble", "obvious"),
        ("Tennis", "wimbledon", "obvious"), ("Boxing", "knockout", "medium"),
        ("Golf", "birdie", "medium"), ("Swimming", "butterfly", "medium"),
        ("Archery", "fletching", "subtle"), ("Rowing", "regatta", "subtle"),
    ],
    "Animals": [
        ("Elephant", "trunk", "obvious"), ("Giraffe", "neck", "obvious"),
        ("Penguin", "tuxedo", "obvious"), ("Camel", "hump", "medium"),
        ("Owl", "hoot", "medium"), ("Bat", "echolocation", "medium"),
        ("Chameleon", "colour change", "subtle"), ("Platypus", "venom", "subtle"),
    ],
}

DESCRIPTIONS = {
    "Foods": [("something you eat", "obvious"), ("served hot", "subtle")],
    "Sports": [("played with a team", "obvious"), ("needs stamina", "subtle")],
    "Animals": [("lives in the wild", "obvious"), ("has four legs", "subtle")],
}


def load(name):
    text = (APP / f"{DECKS[name]}.swift").read_text()
    return [{"word": w, "hints": HINT.findall(h)} for w, h in CARD.findall(text)]


def plant(deck, category, seed=20261122):
    """Return a dirtied copy of the deck and the list of what was planted.

    A planted hint always REPLACES one, so card length never changes and the
    shape of the deck gives nothing away. Each card takes at most one fault,
    because a card riddled with them stops resembling anything a generator
    would produce.
    """
    rng = random.Random(seed)
    dirty = [{"word": c["word"], "hints": list(c["hints"])} for c in deck]
    by_word = {c["word"]: i for i, c in enumerate(dirty)}
    faults = []
    used = set()

    def put(word, hint, rule, tier):
        index = by_word.get(word)
        if index is None or word in used:
            return
        card = dirty[index]
        if any(h.lower() == hint.lower() for h in card["hints"]):
            return
        slot = rng.randrange(len(card["hints"]))
        faults.append({
            "word": word, "slot": slot, "planted": hint,
            "replaced": card["hints"][slot], "rule": rule, "tier": tier,
        })
        card["hints"][slot] = hint
        used.add(word)

    # 1. pointers, written by hand
    for word, hint, tier in POINTERS.get(category, []):
        put(word, hint, "points_at_one", tier)

    # 2. part of the answer, derived from each word
    candidates = [c["word"] for c in deck if c["word"] not in used]
    rng.shuffle(candidates)
    for tier, make in PART_OF_ANSWER.items():
        for word in list(candidates):
            hint = make(word)
            # Only plant it if it really is an echo and not already there.
            if len(hint) > 2 and word not in used:
                put(word, hint, "part_of_answer", tier)
                candidates.remove(word)
                break

    # 3. restating the category
    for hint, tier in TOO_GENERAL.get(category, []):
        free = [c["word"] for c in deck if c["word"] not in used]
        if free:
            put(rng.choice(free), hint, "too_general", tier)

    # 4. descriptions rather than things
    for hint, tier in DESCRIPTIONS.get(category, []):
        free = [c["word"] for c in deck if c["word"] not in used]
        if free:
            put(rng.choice(free), hint, "description", tier)

    # 5. the same hint twice on one card
    free = [c for c in dirty if c["word"] not in used]
    for card in free[:3]:
        slot = rng.randrange(1, len(card["hints"]))
        faults.append({
            "word": card["word"], "slot": slot, "planted": card["hints"][0],
            "replaced": card["hints"][slot], "rule": "same_as_another",
            "tier": "medium",
        })
        card["hints"][slot] = card["hints"][0]
        used.add(card["word"])

    return dirty, faults


def main():
    OUT.mkdir(exist_ok=True)
    everything = {}

    for category in DECKS:
        clean = load(category)
        dirty, faults = plant(clean, category)
        everything[category] = {
            "category": category,
            "clean_deck": clean,
            "dirty_deck": dirty,
            "faults": faults,
        }
        tiers = {}
        rules = {}
        for f in faults:
            tiers[f["tier"]] = tiers.get(f["tier"], 0) + 1
            rules[f["rule"]] = rules.get(f["rule"], 0) + 1
        print(f"{category:8} {len(faults):3} planted   "
              f"tiers={dict(sorted(tiers.items()))}  rules={dict(sorted(rules.items()))}")

    path = OUT / "synthetic.json"
    path.write_text(json.dumps(everything, indent=1, ensure_ascii=False))
    print(f"\nwritten to {path}")


if __name__ == "__main__":
    main()
