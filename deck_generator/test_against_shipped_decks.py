"""Check the generator's rules against the decks that shipped.

The three decks in the app are the closest thing this project has to a gold
standard. 300 cards and 1500 hints, every one of them read by a person, with
210 replaced during the audit. Whatever the generator considers acceptable
should agree with that, and where it does not, one of the two is wrong.

That makes these tests useful in both directions:

    a filter that rejects a shipped hint is probably too strict
    a shipped hint that breaks a rule the generator enforces is a deck bug

Nothing here calls a model. The decks are parsed straight out of the Swift
source, so they cannot drift from what the app actually plays with.

    python3 -m unittest test_against_shipped_decks -v
"""

import re
import unittest
from pathlib import Path

import deck_generator as gen

APP = Path(__file__).parent.parent / "imposter_app" / "Imposter"
DECK_FILES = {
    "Foods": APP / "DeckFoods.swift",
    "Sports": APP / "DeckSports.swift",
    "Animals": APP / "DeckAnimals.swift",
}

CARD = re.compile(
    r'Card\(\s*word:\s*"((?:[^"\\]|\\.)*)"\s*,\s*hints:\s*\[([^\]]*)\]',
    re.DOTALL,
)
HINT = re.compile(r'"((?:[^"\\]|\\.)*)"')


def load(path):
    """Pull (word, hints) out of a Swift deck file."""
    source = path.read_text()
    return [
        (word, HINT.findall(hints))
        for word, hints in CARD.findall(source)
    ]


class ShippedDecks(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.decks = {name: load(path) for name, path in DECK_FILES.items()}
        cls.cards = [(deck, w, h) for deck, cards in cls.decks.items() for w, h in cards]

    # MARK: the decks are what we think they are

    def test_all_three_decks_parse(self):
        for name, cards in self.decks.items():
            self.assertEqual(len(cards), 100, f"{name} should have 100 cards")

    def test_every_card_has_five_hints(self):
        for deck, word, hints in self.cards:
            self.assertEqual(len(hints), 5, f"{deck}/{word}")

    def test_fifteen_hundred_hints_in_total(self):
        total = sum(len(h) for _, _, h in self.cards)
        self.assertEqual(total, 1500)

    # MARK: the rules the generator enforces, applied to human work
    #
    # Each of these is a filter that runs on generated decks. If one fires on
    # a shipped hint, the filter is wrong, because a person looked at that
    # hint and kept it.

    # This list is empty, and the test below keeps it that way.
    #
    # It briefly held Sports/Baseball: 'bases', found by this very test and
    # fixed in the audit that followed. The guard stays because a stale
    # exception is how the next real problem gets hidden.
    KNOWN_DECK_FLAWS = set()

    def test_no_shipped_hint_echoes_its_own_word(self):
        offenders = {
            f"{deck}/{word}: {hint!r}"
            for deck, word, hints in self.cards
            for hint in hints
            if gen.echoes_word(hint, word)
        }
        self.assertEqual(
            offenders - self.KNOWN_DECK_FLAWS, set(),
            "the stem filter would reject these",
        )

    def test_no_exception_outlives_its_fix(self):
        # If a listed flaw gets fixed, this fails and the entry should go.
        offenders = {
            f"{deck}/{word}: {hint!r}"
            for deck, word, hints in self.cards
            for hint in hints
            if gen.echoes_word(hint, word)
        }
        self.assertEqual(offenders, self.KNOWN_DECK_FLAWS)

    def test_no_shipped_hint_restates_its_category(self):
        for name, cards in self.decks.items():
            banned = gen.banned_from_topic(name)
            offenders = [
                f"{name}/{word}: {hint!r}"
                for word, hints in cards
                for hint in hints
                if gen.stem(hint) in banned
            ]
            self.assertEqual(offenders, [], "the category filter would reject these")

    def test_no_card_repeats_a_hint(self):
        for deck, word, hints in self.cards:
            stems = [gen.stem(h) for h in hints]
            self.assertEqual(len(set(stems)), len(stems), f"{deck}/{word}: {hints}")

    def test_no_hint_is_blank(self):
        for deck, word, hints in self.cards:
            for hint in hints:
                self.assertTrue(hint.strip(), f"{deck}/{word}")

    def test_cleaning_a_shipped_deck_changes_nothing(self):
        # The strongest form of the same claim: run the whole filter chain
        # over human approved work and nothing should be removed.
        for name, cards in self.decks.items():
            deck = [{"word": w, "hints": h} for w, h in cards]
            cleaned, dropped = gen.clean_deck(deck, name)
            self.assertEqual(
                sum(dropped.values()), 0,
                f"{name}: filters removed {dropped}",
            )
            self.assertEqual(len(cleaned), len(deck))

    # MARK: what a good hint looks like, measured
    #
    # These describe the shape of human written hints. They are what a
    # generated deck should resemble, and the numbers here are where any
    # threshold for judging one should come from.

    def test_hints_are_one_or_two_words(self):
        long_ones = [
            f"{deck}/{word}: {hint!r}"
            for deck, word, hints in self.cards
            for hint in hints
            if len(hint.split()) > 2
        ]
        self.assertEqual(long_ones, [], "hints should be one or two words")

    def test_hints_are_lowercase(self):
        # Proper nouns are allowed, so this checks the common case rather
        # than every hint.
        capitals = sum(
            1 for _, _, hints in self.cards for h in hints if h[:1].isupper()
        )
        self.assertLess(capitals / 1500, 0.15, "most hints should be lowercase")

    def test_most_hints_are_shared_between_cards(self):
        # The defence is repetition. A hint belonging to only one card in a
        # hundred is a pointer, and the audited decks should mostly avoid
        # that. This number is the bar a generated deck should clear.
        for name, cards in self.decks.items():
            spread = {}
            for word, hints in cards:
                for hint in hints:
                    spread.setdefault(gen.stem(hint), set()).add(word)
            unique = sum(1 for words in spread.values() if len(words) == 1)
            share = unique / len(spread)
            self.assertLess(
                share, 0.90,
                f"{name}: {share:.0%} of hints belong to only one card",
            )

    def test_no_hint_is_the_answer(self):
        for deck, word, hints in self.cards:
            for hint in hints:
                self.assertNotEqual(
                    gen.stem(hint), gen.stem(word), f"{deck}/{word}: {hint!r}"
                )


class CleanDeckInvariants(unittest.TestCase):
    """Whatever goes in, these hold on the way out.

    clean_deck is the last thing to touch a deck before it is written, so its
    output is what the database and the game have to cope with. These are the
    promises everything downstream is built on.
    """

    messy = [
        {"word": "cutting board", "hints": ["board", "wood", "", "wood", "knife"]},
        {"word": "Cutting Board", "hints": ["counter"]},
        {"word": "", "hints": ["nothing"]},
        {"word": "kettle", "hints": ["  ", "\t", "steam", "water", "tea", "stove", "lid"]},
        {"word": "oven", "hints": []},
        {"nonsense": True},
    ]

    def setUp(self):
        self.cleaned, _ = gen.clean_deck(self.messy, "kitchen things")

    def test_every_card_has_a_word(self):
        for card in self.cleaned:
            self.assertTrue(card["word"].strip())

    def test_every_card_has_between_one_and_five_hints(self):
        for card in self.cleaned:
            self.assertGreaterEqual(len(card["hints"]), 1)
            self.assertLessEqual(len(card["hints"]), gen.HINTS_PER_WORD)

    def test_no_hint_is_blank(self):
        for card in self.cleaned:
            for hint in card["hints"]:
                self.assertTrue(hint.strip())

    def test_no_card_repeats_a_hint(self):
        for card in self.cleaned:
            stems = [gen.stem(h) for h in card["hints"]]
            self.assertEqual(len(set(stems)), len(stems))

    def test_no_hint_echoes_its_word(self):
        for card in self.cleaned:
            for hint in card["hints"]:
                self.assertFalse(gen.echoes_word(hint, card["word"]))

    def test_no_word_appears_twice(self):
        stems = [gen.stem(c["word"]) for c in self.cleaned]
        self.assertEqual(len(set(stems)), len(stems))

    def test_a_card_that_loses_everything_is_dropped(self):
        words = [c["word"] for c in self.cleaned]
        self.assertNotIn("oven", words)


if __name__ == "__main__":
    unittest.main()
