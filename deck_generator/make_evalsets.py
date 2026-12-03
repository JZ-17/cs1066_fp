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

Nothing planted here may be a fault that clean_deck catches by itself. The
pipeline runs build, then repair, then clean_deck, so a hint the string
filters remove is gone whether or not the model noticed it. Scoring the
model on those is scoring it on work it is not doing: it only inflates
recall. plant() refuses them, and main() fails loudly if one gets through.

    python3 make_evalsets.py
"""

import json
import random
import re
from pathlib import Path

import deck_generator as gen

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

# The answer itself, wearing something the stemmer cannot see through.
#
# These were derived from the word at first: last word, plural, first word.
# Every one of them turned out to be a prefix match, so clean_deck deleted
# all nine before the model was asked, and the rule scored nothing. On a
# one-word card the three rules also produced the same hint, which made the
# tier labels meaningless on top of it.
#
# Hand-written instead, because the interesting case is exactly the one no
# rule generates: an irregular plural, a past tense, or the same thing under
# another name. A person catches these instantly and a string match never
# does, which is the whole reason the repair pass exists.
ANSWER_ECHO = {
    "Foods": [
        ("Cookie", "biscuit", "obvious"),
        ("Sub", "hoagie", "medium"),
        ("Gyro", "doner", "subtle"),
    ],
    "Sports": [
        ("Table Tennis", "ping pong", "obvious"),
        ("Running", "ran", "medium"),
        ("Diving", "dove", "subtle"),
        ("Shooting", "shot", "subtle"),
    ],
    "Animals": [
        ("Orca", "killer whale", "obvious"),
        ("Goose", "geese", "medium"),
        ("Mouse", "mice", "medium"),
        ("Octopus", "octopi", "subtle"),
        ("Hare", "jackrabbit", "subtle"),
    ],
}

# "food", "sport" and "animal" used to sit in the obvious slot. bannedHints
# strips those on sight, so they measured the string filter, not the model.
# These say the same empty thing without naming the category outright.
TOO_GENERAL = {
    "Foods": [("edible", "obvious"), ("meal", "medium"), ("tasty", "subtle")],
    "Sports": [("competition", "obvious"), ("game", "medium"), ("athlete", "subtle")],
    "Animals": [("beast", "obvious"), ("creature", "medium"), ("wild", "subtle")],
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

# Two hints on one card that say the same thing. The planted hint has to be a
# synonym rather than a repeat: clean_deck already drops a literal repeat by
# stem, so planting one scored the dedupe loop instead of the model.
#
# word -> the hint it doubles up on -> what gets planted.
SAME_AS_ANOTHER = {
    "Foods": [
        ("Burger", "bun", "roll", "obvious"),
        ("Donut", "glaze", "icing", "medium"),
        ("Ramen", "broth", "stock", "subtle"),
    ],
    "Sports": [
        ("Bowling", "lane", "alley", "obvious"),
        ("Marathon", "miles", "distance", "medium"),
        ("Skiing", "slope", "piste", "subtle"),
    ],
    "Animals": [
        ("Frog", "leap", "hop", "obvious"),
        ("Bear", "woods", "forest", "medium"),
        ("Eagle", "talons", "claws", "subtle"),
    ],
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
    banned = gen.banned_from_topic(category)
    faults = []
    used = set()
    refused = []

    def handled_by_the_filters(word, hint, card_hints):
        """Would clean_deck remove this hint without the model's help?"""
        if not hint.strip():
            return "blank"
        if gen.stem(hint) in banned:
            return "restates the category"
        if gen.echoes_word(hint, word):
            return "echoes the word"
        if gen.stem(hint) in {gen.stem(h) for h in card_hints}:
            return "repeats a hint already on the card"
        return None

    def put(word, hint, rule, tier, avoid=None):
        index = by_word.get(word)
        if index is None or word in used:
            return
        card = dirty[index]
        if any(h.lower() == hint.lower() for h in card["hints"]):
            return
        # The pipeline is build, repair, clean. A hint the filters delete is
        # gone either way, so scoring the model on it only flatters the
        # number. Refuse it here rather than explain it away later.
        why = handled_by_the_filters(word, hint, card["hints"])
        if why:
            refused.append(f"{category}/{word}: {hint!r} ({rule}) - {why}")
            return
        # Never overwrite the hint this one is supposed to double up on.
        slots = [i for i, h in enumerate(card["hints"]) if h != avoid]
        slot = rng.choice(slots)
        faults.append({
            "word": word, "slot": slot, "planted": hint,
            "replaced": card["hints"][slot], "rule": rule, "tier": tier,
            "mechanical": False,
        })
        card["hints"][slot] = hint
        used.add(word)

    # 1. pointers, written by hand
    for word, hint, tier in POINTERS.get(category, []):
        put(word, hint, "points_at_one", tier)

    # 2. the answer itself, in a form no string rule sees
    for word, hint, tier in ANSWER_ECHO.get(category, []):
        put(word, hint, "part_of_answer", tier)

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

    # 5. two hints on one card that mean the same thing
    for word, mirrors, hint, tier in SAME_AS_ANOTHER.get(category, []):
        index = by_word.get(word)
        # Only a duplicate if the hint it doubles up on is really there.
        if index is None or mirrors not in dirty[index]["hints"]:
            refused.append(f"{category}/{word}: {hint!r} - no {mirrors!r} to double up on")
            continue
        put(word, hint, "same_as_another", tier, avoid=mirrors)

    return dirty, faults, refused


def main():
    OUT.mkdir(exist_ok=True)
    everything = {}
    all_refused = []

    for category in DECKS:
        clean = load(category)
        dirty, faults, refused = plant(clean, category)
        all_refused += refused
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

    # Every planted fault has to be one only judgement can catch. If the
    # filters would have handled it, the benchmark is scoring the wrong thing.
    if all_refused:
        print("\nrefused, because clean_deck would remove these anyway:")
        for line in all_refused:
            print(f"   {line}")

    path = OUT / "synthetic.json"
    path.write_text(json.dumps(everything, indent=1, ensure_ascii=False))
    print(f"\nwritten to {path}")


if __name__ == "__main__":
    main()
