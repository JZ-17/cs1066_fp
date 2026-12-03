"""Check that the fault sets say something true.

An eval set is ground truth: every number the repair pass scores is measured
against it. If a fault is labelled in the wrong place, or is not really a
fault, the benchmark reports a number that means nothing, and does it
confidently. Nothing else in the suite would notice.

So these tests ask the set the same questions a reviewer would:

    is the fault where the file says it is
    is it really a fault
    is it a fault only JUDGEMENT can catch
    does the dirty deck differ from the clean one only where it should

That third one is the one that bit. The planted part_of_answer faults were
derived from the word itself, which made every one of them a prefix match,
so clean_deck deleted all nine before the model was ever asked. The same
went for 'food'/'sport'/'animal' and for the literal repeated hints. 21 of
54 faults were scoring the string filters while claiming to score the model.

    python3 -m unittest test_evalsets -v
"""

import json
import unittest
from pathlib import Path

import deck_generator as gen
import make_evalsets

EVALSETS = Path(__file__).parent / "evalsets"
TIERS = {"obvious", "medium", "subtle"}
RULES = {"points_at_one", "part_of_answer", "too_general", "description",
         "same_as_another"}


def load(name):
    return json.loads((EVALSETS / f"{name}.json").read_text())


def bad_hint(fault):
    """The faulty hint, whichever set it came from."""
    return fault.get("planted") or fault.get("bad")


class GroundTruthPointsAtSomethingReal(unittest.TestCase):
    """Whatever the file says is wrong has to actually be in the deck."""

    def test_both_sets_are_present(self):
        for name in ("synthetic", "natural"):
            self.assertTrue((EVALSETS / f"{name}.json").exists(),
                            f"{name}.json missing. Run make_evalsets.py.")

    def test_every_fault_sits_where_the_file_says(self):
        for name in ("synthetic", "natural"):
            for category, entry in load(name).items():
                cards = {c["word"]: c["hints"] for c in entry["dirty_deck"]}
                for f in entry["faults"]:
                    hints = cards.get(f["word"])
                    self.assertIsNotNone(
                        hints, f"{name} {category}/{f['word']}: no such card")
                    self.assertLess(f["slot"], len(hints),
                                    f"{name} {category}/{f['word']}: slot off the end")
                    self.assertEqual(
                        hints[f["slot"]].lower(), bad_hint(f).lower(),
                        f"{name} {category}/{f['word']}: slot {f['slot']} does "
                        f"not hold the faulty hint",
                    )

    def test_no_fault_is_recorded_twice(self):
        for name in ("synthetic", "natural"):
            for category, entry in load(name).items():
                keys = [(f["word"], f["slot"]) for f in entry["faults"]]
                self.assertEqual(len(keys), len(set(keys)), f"{name} {category}")

    def test_the_decks_are_still_whole(self):
        # Planting replaces a hint, it never adds or removes one. A deck that
        # changed shape would tell the model where to look.
        for category, entry in load("synthetic").items():
            clean = {c["word"]: c["hints"] for c in entry["clean_deck"]}
            self.assertEqual(len(entry["dirty_deck"]), len(clean))
            for card in entry["dirty_deck"]:
                self.assertEqual(len(card["hints"]), len(clean[card["word"]]),
                                 f"{category}/{card['word']}")

    def test_the_dirty_deck_differs_only_at_the_faults(self):
        for category, entry in load("synthetic").items():
            clean = {c["word"]: c["hints"] for c in entry["clean_deck"]}
            expected = {(f["word"], f["slot"]) for f in entry["faults"]}
            actual = {
                (card["word"], i)
                for card in entry["dirty_deck"]
                for i, hint in enumerate(card["hints"])
                if hint != clean[card["word"]][i]
            }
            self.assertEqual(actual, expected, f"{category}: undeclared edits")


class EveryFaultNeedsJudgement(unittest.TestCase):
    """The point of the benchmark is what the string filters CANNOT do."""

    @staticmethod
    def mechanical(hint, word, banned, card_hints):
        if not hint.strip():
            return "blank"
        if gen.stem(hint) in banned:
            return "restates the category"
        if gen.echoes_word(hint, word):
            return "echoes the word"
        others = [h for h in card_hints if h.lower() != hint.lower()]
        if gen.stem(hint) in {gen.stem(h) for h in others}:
            return "repeats another hint on the card"
        return None

    def test_no_planted_fault_is_one_clean_deck_already_catches(self):
        offenders = []
        for category, entry in load("synthetic").items():
            banned = gen.banned_from_topic(category)
            cards = {c["word"]: c["hints"] for c in entry["dirty_deck"]}
            for f in entry["faults"]:
                why = self.mechanical(
                    bad_hint(f), f["word"], banned, cards[f["word"]])
                if why:
                    offenders.append(
                        f"{category}/{f['word']}: {bad_hint(f)!r} - {why}")
        self.assertEqual(
            offenders, [],
            "these are removed by clean_deck whatever the model does, so "
            "scoring them inflates recall",
        )

    def test_a_planted_fault_really_replaced_something(self):
        for category, entry in load("synthetic").items():
            for f in entry["faults"]:
                self.assertNotEqual(
                    gen.stem(f["planted"]), gen.stem(f["replaced"]),
                    f"{category}/{f['word']}: planted the hint it replaced",
                )

    def test_no_planted_hint_is_another_cards_answer(self):
        # Naming another word in the deck is allowed in the game, so it would
        # not be a fault, and labelling it one would punish a correct pass.
        for category, entry in load("synthetic").items():
            words = {gen.stem(c["word"]) for c in entry["dirty_deck"]}
            for f in entry["faults"]:
                self.assertNotIn(
                    gen.stem(f["planted"]), words,
                    f"{category}/{f['word']}: {f['planted']!r} is another card",
                )


class TheSetIsBalancedEnoughToReadPerTier(unittest.TestCase):
    """A per-tier number computed from two samples is not a number."""

    def setUp(self):
        self.data = load("synthetic")
        self.faults = [f for e in self.data.values() for f in e["faults"]]

    def test_the_labels_are_ones_the_scorer_knows(self):
        for f in self.faults:
            self.assertIn(f["tier"], TIERS)
            self.assertIn(f["rule"], RULES)

    def test_every_tier_has_enough_to_report(self):
        for tier in TIERS:
            n = sum(1 for f in self.faults if f["tier"] == tier)
            self.assertGreaterEqual(n, 10, f"only {n} {tier} faults")

    def test_every_rule_has_enough_to_report(self):
        for rule in RULES:
            n = sum(1 for f in self.faults if f["rule"] == rule)
            self.assertGreaterEqual(n, 5, f"only {n} {rule} faults")

    def test_no_single_card_carries_two_faults(self):
        # A card riddled with faults stops resembling a generated one.
        words = [(f["word"]) for f in self.faults]
        self.assertEqual(len(words), len(set(words)))


class TheNaturalSetIsWhatTheAuditActuallyDid(unittest.TestCase):

    def setUp(self):
        self.data = load("natural")

    def test_it_holds_the_faults_the_audit_replaced(self):
        total = sum(len(e["faults"]) for e in self.data.values())
        self.assertGreaterEqual(total, 90, "faults went missing")

    def test_no_fix_was_merely_cosmetic(self):
        # Replacing "bases" with "base" is a spelling change, not a fault
        # being fixed, and it does not belong in a recall denominator.
        for category, entry in self.data.items():
            for f in entry["faults"]:
                before, after = f["bad"], f.get("replaced_with", "")
                if after:
                    self.assertNotEqual(
                        gen.stem(before), gen.stem(after),
                        f"{category}/{f['word']}: {before!r} -> {after!r}",
                    )

    def test_the_one_mechanical_fault_is_known(self):
        # Sports/Baseball 'bases' was a real flaw in a shipped deck, so it
        # stays in the record. It is also a prefix match, so clean_deck gets
        # it with no model involved. The scorer keeps it out of judged%.
        mech = []
        for category, entry in self.data.items():
            banned = gen.banned_from_topic(category)
            for f in entry["faults"]:
                if gen.echoes_word(f["bad"], f["word"]) or gen.stem(f["bad"]) in banned:
                    mech.append(f"{category}/{f['word']}: {f['bad']!r}")
        self.assertEqual(mech, ["Sports/Baseball: 'bases'"])


class ThePlantingIsReproducible(unittest.TestCase):

    def test_running_it_again_gives_the_same_set(self):
        # Seeded, so a rebuild cannot quietly move the ground truth under a
        # number someone already wrote down.
        stored = load("synthetic")
        for category in make_evalsets.DECKS:
            clean = make_evalsets.load(category)
            _, faults, refused = make_evalsets.plant(clean, category)
            self.assertEqual(faults, stored[category]["faults"], category)
            self.assertEqual(refused, [], f"{category}: {refused}")


if __name__ == "__main__":
    unittest.main()
