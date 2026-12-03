"""Deck generator for the Imposter game.

Two calls, in order:

    1. build    topic -> words, each with five hints
    2. repair   the whole deck -> the same deck with bad hints rewritten

The topic screening that used to be its own call is folded into step 1. It was
a whole round trip to learn almost nothing, and the generator has to understand
the topic anyway.

Step 2 is given the entire deck rather than one card at a time, because the
rule that matters most is about the deck as a whole. A hint is bad when it
points at exactly one word, and you cannot see that without the other words.

Both steps share HINT_RULES, so the thing that writes hints and the thing that
judges them cannot drift apart.

Every call is stateless: no conversation history is sent or kept.

Usage:
    python3 deck_generator.py
    python3 deck_generator.py --topic "NFL quarterbacks" --count 10
    python3 deck_generator.py --topic "sharks" --count 20 --no-repair
"""

import argparse
import csv
import json
import re
import os
import sys
import time

from google import genai
from google.genai import errors, types

# gemini-3.8-flash was returning 503 on every call when this was written, and
# flash-lite answered in 2s where 3.6-flash took 13s. The prompts are long and
# specific, so there is little left for a bigger model to work out.
MODEL = os.environ.get("GEMINI_MODEL", "gemini-3.1-flash-lite")
HINTS_PER_WORD = 5
MIN_WORDS = 1
MAX_WORDS = 100
TIMEOUT_MS = 90_000  # give up rather than hang forever


# ---------------------------------------------------------------------------
# The rulebook
# ---------------------------------------------------------------------------
#
# This is the method used by hand on the three decks that ship with the app,
# written down. Both prompts include it verbatim.
#
# The calibration came from watching people play. The question is not "is this
# hint related to the word", it is "would a middle schooler say the word the
# moment they heard this". If yes, the round is over before it starts.

HINT_RULES = """A hint is one or two lowercase words naming something the answer
makes you think of. It is never a description or a definition.

Seven ways a hint fails. Any one of them makes it unusable.

1. GIVES IT AWAY. A middle schooler hearing the hint says the answer straight
   away. This is the most common failure and the one to be hardest on.
   Soccer: "messi" is bad. One name, one sport, everybody knows it.
   Taco: "tuesday" is bad. Ice Cream: "truck" is bad.
   Gymnastics: "beam" is bad. Clownfish: "lost" is bad.
   Being short does not make a hint safe. Being famous makes it unsafe.

2. POINTS AT ONE WORD ONLY. Read the hint next to every other word in this
   deck. If it could sensibly belong to just one of them, it is a pointer.
   A good hint fits five or ten of the words and settles on none.
   Basketball: "hoop" and "dribble" are bad. "squeak" and "driveway" are good.

3. PART OF THE ANSWER. The hint shares a word or a stem with the answer.
   Onion Rings: "rings" is bad. Snowboarding: "board" is bad.
   Crow: "scarecrow" is bad. Kickball: "kick" is bad.
   Blue Jay: "blue" is bad.

4. SAYS THE SAME AS ANOTHER HINT on the same card. Five hints should open five
   different doors. "oven" and "baked" on one card is really four hints.

5. TOO OBSCURE TO BLUFF WITH. Specialist jargon is not ambiguous, it is just
   unknown. A player who draws it has nothing to say.
   Cycling: "peloton". Rowing: "coxswain". Climbing: "belay".
   Darts: "oche". Polo: "chukka". Risotto: "saffron".
   Aim for a word an ordinary 13 year old has heard.

6. IT IS A DESCRIPTION. "man's best friend" for Dog, or "points scored in a
   hoop" for Basketball. Name a thing, do not explain the answer.
7. TOO GENERAL TO BE ANY USE. The hint is the category wearing a different
   hat, or it fits every word in the deck equally well. Rule 2 is about a hint
   that narrows to one word. This is the opposite failure, and it is just as
   useless: a hint that narrows to nothing.
   The imposter is already told the category. A hint that repeats it hands
   them exactly what they had.
   A deck of breakfast foods: "breakfast" is bad, "morning" is weak.
   A deck of animals: "creature" is bad. A deck of sports: "game" is bad.
   Aim to narrow the field to five or ten of the words. Not one, not all.


What a good hint looks like. Dog: "john wick", "leash", "backyard". Each one
is ordinary, each one could belong to several words, none of them is the
answer wearing a hat.

Hints may repeat across different cards. That is good, because it makes the
imposter harder to spot."""


# ---------------------------------------------------------------------------
# Talking to the model
# ---------------------------------------------------------------------------

def ask_model(client, prompt, schema):
    """Send one stateless request and return the reply as parsed JSON.

    The schema constrains decoding, which is both faster and more reliable
    than asking for free-form JSON. Thinking is low because both calls here
    are short and well specified. The server occasionally returns 503/504
    under load, so a slow call is retried rather than failing the run.
    """
    config = types.GenerateContentConfig(
        response_mime_type="application/json",
        response_schema=schema,
        thinking_config=types.ThinkingConfig(thinking_level="low"),
    )
    for attempt in range(3):
        try:
            response = client.models.generate_content(
                model=MODEL, contents=prompt, config=config
            )
            return json.loads(response.text)
        except errors.ServerError as err:
            if attempt == 2:
                raise
            wait = 3 * (attempt + 1)
            print(f"  Model was busy ({err.code}); retrying in {wait}s...")
            time.sleep(wait)
        except Exception as err:
            # Some models reject thinking_level; retry once without it.
            if "thinking" not in str(err).lower() or config.thinking_config is None:
                raise
            config.thinking_config = None


def build_deck(client, topic, count):
    """Step 1. Topic in, words and hints out.

    Also screens the topic, which used to be a separate call. A topic is only
    turned down when it is so broad the words could come from anywhere. That
    judgement needs no round trip of its own, and the generator has to read the
    topic regardless.

    Returns a dict: usable (bool), reason (str), deck (list of word and hints).
    """
    prompt = f"""You build word decks for the party game Imposter. One player at
the table does not know the secret word. They see only the category and a
single hint, and they have to bluff.

The topic a player asked for:
"{topic}"

First decide whether you can build a deck of {count} distinct words from it.
Turn it down only if it is so broad the words could come from anywhere, like
"stuff" or "things". If you can build it, do, and leave the reason short.

{HINT_RULES}

Produce exactly {count} distinct words, each with exactly {HINTS_PER_WORD}
hints. Before you write a hint, read it against the other words you have
already chosen and ask whether it points at one of them.
"""
    schema = {
        "type": "object",
        "properties": {
            "usable": {"type": "boolean"},
            "reason": {"type": "string"},
            "deck": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "word": {"type": "string"},
                        "hints": {"type": "array", "items": {"type": "string"}},
                    },
                    "required": ["word", "hints"],
                },
            },
        },
        "required": ["usable", "reason", "deck"],
    }
    return ask_model(client, prompt, schema)


# Why a hint was replaced. Short codes so runs can be counted and compared,
# and so the rejects can later be used as labelled examples of each failure.
REASON_CODES = [
    "gives_it_away",   # a middle schooler says the answer straight away
    "points_at_one",   # fits exactly one word in this deck
    "too_general",     # fits every word, or just restates the category
    "part_of_answer",  # shares a word or a stem with the answer
    "same_as_another", # repeats another hint on the same card
    "too_obscure",     # jargon a player could not bluff with
    "description",     # explains the answer instead of naming a thing
    "format",          # more than two words, or not lowercase
]


# The repair prompt, as a constant rather than a string built inside the
# function that sends it.
#
# eval_repair.py scores THIS text. If it were copied there instead, the copy
# would drift and the score would stop describing what actually ships. That
# has already happened twice between the Python and TypeScript rulebooks.
REPAIR_PROMPT_BODY = f"""You are the second pass over a deck for the party game
Imposter. A generator has written the deck below. Your job is to find the hints
that fail and replace them.

{HINT_RULES}

Go through the deck and replace the hints that fail.

The test that matters: name the other words IN THIS DECK that the same hint
could plausibly belong to. Not words in general, the other words sitting in
this deck. Three or more and the hint is doing its job. Fewer than two and it
is a pointer, so replace it.

A player who draws a pointer is caught on their first turn and the round is
over before it starts.

Worked examples from a real kitchen deck:
  "smoothie" for Blender. Kettle? Grater? Colander? No. Replace it.
  "grease" for Frying Pan. Spatula yes, Oven yes, Trash Can yes. Keep it.
  "pasta" for Colander. Only the colander. Replace it.
  "knuckles" for Grater. Peeler yes, Knife yes. Keep it.

Test every hint in the deck, not a sample. A deck of this size usually has
somewhere between one in ten and one in six of its hints bad. Finding only
one or two means you did not test them.

That number is a guide to how hard to look, not a target to hit. Measured on
a deck with eight known faults, telling the model to expect sixteen made it
change nine hints instead of seven and caught no more of the real ones. The
extra edits all landed on hints that were fine. If you are unsure about a
hint, leave it.

Two faults are already removed before you see the deck, so do not spend
effort on them: hints that repeat the category, and hints that share a word
or a stem with their own answer. What is left for you is the judgement call,
which is the hint that could only ever belong to one word in this deck.

For each hint you replace, name three other words in this deck the
replacement also fits. If you cannot name three, your replacement is a
pointer too, and you need a different one.

What a replacement has to be. This matters as much as what you removed.

A hint names a THING. Something you could point at, picture, or hold. It is
never an activity, a category, or an abstraction. Fixing a pointer by
reaching for a vaguer word is not a fix, it is a different failure.

These replacements were all wrong, from a real run:
  "cold" became "food storage". That is a category, not a thing.
  "hot" became "reheating". That is an activity.
  "smoothie" became "liquids". That is an abstraction.
  "pasta" became "rinsing". An activity again.
  "soup" became "tinned goods". A category again.
A word ending in "ing" is almost always one of these. So is any word you
would find as a heading rather than on a shelf.

Better answers for those same hints: "hum", "magnet", "ice", "sink", "shelf".
Each is a thing, each is ordinary, each fits several of the words.

Also: when you name the other words a replacement fits, name words OTHER than
the one you are fixing. Listing the card's own word tells nobody anything and
means you have not done the test.

Reason codes: {", ".join(REASON_CODES)}"""


def repair_hints(client, deck):
    """Step 2. Rewrite the hints that fail, leave the ones that pass.

    The whole deck goes in one request on purpose. Rule 2 is about a hint next
    to every other word in the deck, so a card at a time cannot see it.

    Returns a dict: deck (the repaired deck), changes (what was replaced and
    why). The changes are worth keeping. Every one is a labelled example of a
    bad hint, which is the thing that is otherwise expensive to collect.
    """
    listing = json.dumps(
        [{"word": row.get("word", ""), "hints": row.get("hints", [])} for row in deck],
        ensure_ascii=False,
        indent=1,
    )

    prompt = REPAIR_PROMPT_BODY + f"\n\nThe deck:\n{listing}\n"

    schema = {
        "type": "object",
        "properties": {
            "deck": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "word": {"type": "string"},
                        "hints": {"type": "array", "items": {"type": "string"}},
                    },
                    "required": ["word", "hints"],
                },
            },
            "examined": {"type": "integer"},
            "changes": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {
                        "word": {"type": "string"},
                        "old": {"type": "string"},
                        "new": {"type": "string"},
                        "reason": {"type": "string"},
                        "also_fits": {"type": "array", "items": {"type": "string"}},
                    },
                    "required": ["word", "old", "new", "reason", "also_fits"],
                },
            },
        },
        "required": ["deck", "changes", "examined"],
    }
    return ask_model(client, prompt, schema)


# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Checks that need no model
# ---------------------------------------------------------------------------
#
# These used to live only in the Edge Function, which meant a deck built here
# and a deck built in the app were cleaned differently. They are the same
# rules, written once, and the tests pin them.
#
# The reason they are code rather than another line in the prompt: asking the
# model not to restate the category reduced it from three cases to two, which
# is noise. Checking it in code took it to zero.

STOP_WORDS = {"a", "an", "the", "of", "and", "or", "in", "on", "for"}


def stem(text):
    """Crude stemmer. Enough to collapse microwave/microwaving, board/boards."""
    word = re.sub(r"[^a-z]", "", text.lower())
    # knives -> knife, shelves -> shelf. Irregular enough to be worth the one
    # line, because they are ordinary words that would otherwise slip past.
    if len(word) > 4 and word.endswith("ves"):
        return word[:-3] + "f"
    # "boxes" -> "box", but "cones" -> "cone", not "con". Only -ch, -sh, -s,
    # -x, -z and -o take a true -es plural. Everywhere else the e belongs to
    # the word and the s alone is the plural, which matters because stripping
    # both left every -e word failing to match its own plural: cone/cones
    # stemmed to "cone" and "con" and the duplicate check walked right past.
    if len(word) > 4 and word.endswith("es"):
        root = word[:-2]
        return root if root.endswith(("ss", "ch", "sh", "x", "z", "o")) else word[:-1]
    for suffix in ("ing", "ers", "er", "s"):
        if len(word) > 4 and word.endswith(suffix):
            # "glass" keeps both: stripping one s split it from "glasses".
            if suffix == "s" and word.endswith("ss"):
                break
            return word[: -len(suffix)]
    return word


def banned_from_topic(topic):
    """Words a hint may not be, because they just restate the category.

    The imposter is handed the category to begin with, so a hint repeating it
    gives them nothing and wastes one of the five.
    """
    banned = set()
    for word in re.split(r"[^a-zA-Z0-9]+", topic or ""):
        key = stem(word)
        if len(key) > 2 and key not in STOP_WORDS:
            banned.add(key)
    whole = stem(topic or "")
    if len(whole) > 2:
        banned.add(whole)
    return banned


def echoes_word(hint, word):
    """Does the hint share a word or a stem with its own answer?

    "board" for Cutting Board, "microwaving" for Microwave. The repair pass
    misses these about a third of the time and a string comparison never does.
    """
    word_stems = [s for s in (stem(w) for w in re.split(r"[^a-zA-Z0-9]+", word)) if len(s) > 2]
    hint_stems = [s for s in (stem(h) for h in re.split(r"[^a-zA-Z0-9]+", hint)) if len(s) > 2]
    # Prefix, not substring. "rac" from Racing sits inside "track" purely by
    # accident, and flagging that would reject a good hint. A real echo shares
    # the start of the word: "bas" of Baseball, "microwav" of Microwave.
    return any(
        h == w or h.startswith(w) or w.startswith(h)
        for h in hint_stems
        for w in word_stems
    )


def clean_deck(deck, topic):
    """Drop what no model should have to judge, and report what went.

    Returns (cleaned deck, counts by reason). A card may end up with fewer
    than five hints, which is allowed: a short card beats a card carrying a
    hint that gives the answer away.
    """
    banned = banned_from_topic(topic)
    dropped = {"blank": 0, "restates_category": 0, "echoes_word": 0, "duplicate": 0}
    seen_words = set()
    cleaned = []

    for card in deck:
        word = str(card.get("word", "")).strip()
        if not word or stem(word) in seen_words:
            continue
        seen_words.add(stem(word))

        kept, seen_hints = [], set()
        for hint in card.get("hints", []):
            hint = str(hint).strip()
            if not hint:
                dropped["blank"] += 1
                continue
            key = stem(hint)
            if key in banned:
                dropped["restates_category"] += 1
                continue
            if echoes_word(hint, word):
                dropped["echoes_word"] += 1
                continue
            if key in seen_hints:
                dropped["duplicate"] += 1
                continue
            seen_hints.add(key)
            kept.append(hint)

        if kept:
            cleaned.append({"word": word, "hints": kept[:HINTS_PER_WORD]})

    return cleaned, dropped


def write_csv(rows, path):
    """Write the deck to a CSV: one word per row, followed by its five hints."""
    header = ["word"] + [f"hint{i}" for i in range(1, HINTS_PER_WORD + 1)]
    with open(path, "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(header)
        for row in rows:
            hints = list(row.get("hints", []))[:HINTS_PER_WORD]
            hints += [""] * (HINTS_PER_WORD - len(hints))
            writer.writerow([row.get("word", "")] + hints)


def preview(rows, limit=3):
    """Print the first few rows so the result can be checked by reading it."""
    for row in rows[:limit]:
        print(f"  {row.get('word', '')}")
        for hint in row.get("hints", []):
            print(f"      - {hint}")
    if len(rows) > limit:
        print(f"  ... and {len(rows) - limit} more")


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

def ask_for_count():
    """Prompt until the player gives a word count inside the allowed range."""
    while True:
        raw = input(f"How many words? ({MIN_WORDS}-{MAX_WORDS}): ").strip()
        if raw.isdigit() and MIN_WORDS <= int(raw) <= MAX_WORDS:
            return int(raw)
        print(f"  Please enter a whole number from {MIN_WORDS} to {MAX_WORDS}.")


def main():
    parser = argparse.ArgumentParser(description="Generate an Imposter deck as a CSV.")
    parser.add_argument("--topic", help="deck topic (skips the prompt)")
    parser.add_argument("--count", type=int, help=f"number of words ({MIN_WORDS}-{MAX_WORDS})")
    parser.add_argument("--out", default="deck.csv", help="output CSV path")
    parser.add_argument("--no-repair", action="store_true",
                        help="skip the second pass, to see what the generator alone produces")
    parser.add_argument("--log", default="rejected_hints.json",
                        help="where to save the hints the repair pass replaced")
    parser.add_argument("--list-models", action="store_true",
                        help="print the models your key can use, then exit")
    args = parser.parse_args()

    api_key = os.environ.get("GEMINI_API_KEY")
    if not api_key:
        sys.exit("GEMINI_API_KEY is not set. Run: export GEMINI_API_KEY=your_key")
    client = genai.Client(
        api_key=api_key,
        http_options=types.HttpOptions(timeout=TIMEOUT_MS),
    )

    if args.list_models:
        for model in client.models.list():
            if "generateContent" in (model.supported_actions or []):
                print(model.name)
        return

    count = args.count if args.count else ask_for_count()
    if not MIN_WORDS <= count <= MAX_WORDS:
        sys.exit(f"--count must be from {MIN_WORDS} to {MAX_WORDS}.")

    # Step 1: build. Keep asking until a topic is one we can work with.
    topic = args.topic
    while True:
        if not topic:
            topic = input("Deck topic: ").strip()
        if not topic:
            continue

        print(f"\nBuilding {count} words...")
        result = build_deck(client, topic, count)

        if result.get("usable"):
            break

        print(f"  Cannot use that topic: {result.get('reason', 'too broad')}")
        if args.topic:
            sys.exit("Rerun with a more specific --topic.")
        topic = None

    deck = result.get("deck", [])
    if not deck:
        sys.exit("The generator returned no words. Try rerunning.")
    print(f"  Got {len(deck)} words.")

    # Step 2: repair.
    changes = []
    if args.no_repair:
        print("  Skipping the repair pass.")
    else:
        print("\nChecking the hints...")
        fixed = repair_hints(client, deck)
        repaired = fixed.get("deck", [])
        changes = fixed.get("changes", [])

        # Only take the repaired deck if it still looks like the same deck.
        # A pass that loses cards has misunderstood the job, and the unrepaired
        # deck is better than a short one.
        if len(repaired) == len(deck):
            deck = repaired
            print(f"  Replaced {len(changes)} hints.")
            tally = {}
            for change in changes:
                reason = change.get("reason", "unknown")
                tally[reason] = tally.get(reason, 0) + 1
            for reason, number in sorted(tally.items(), key=lambda kv: -kv[1]):
                print(f"      {number:>3}  {reason}")
        else:
            print(f"  Repair returned {len(repaired)} of {len(deck)} cards. Keeping the original.")
            changes = []

    deck, dropped = clean_deck(deck, topic)
    if any(dropped.values()):
        removed = ", ".join(f"{n} {name}" for name, n in dropped.items() if n)
        print(f"  Filters removed: {removed}")

    write_csv(deck, args.out)
    print(f"\nWrote {len(deck)} words to {args.out}")

    # The replaced hints are labelled examples of bad ones, which is exactly
    # what an evaluator needs and what is otherwise tedious to collect.
    if changes and args.log:
        with open(args.log, "w", encoding="utf-8") as f:
            json.dump({"topic": topic, "changes": changes}, f, indent=2, ensure_ascii=False)
        print(f"Wrote {len(changes)} replaced hints to {args.log}")

    print()
    preview(deck)


if __name__ == "__main__":
    main()
