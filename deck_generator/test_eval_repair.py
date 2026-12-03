"""Check the scorer, using a stand-in for the model.

eval_repair.py turns a model's reply into the numbers everything else gets
judged by. Until now nothing tested it, which meant the one piece that
produces the result was the one piece nobody checked. A scorer that is
wrong does not look wrong: it prints a plausible percentage either way.

No model is called here. The replies are written by hand, so the expected
answer is known exactly, and one of them is run against the real fault set
with a perfect oracle to confirm the whole path lines up end to end.

    python3 -m unittest test_eval_repair -v
"""

import json
import unittest
from pathlib import Path

import deck_generator as gen
import eval_repair as ev

EVALSETS = Path(__file__).parent / "evalsets"

DECK = [
    {"word": "Pizza", "hints": ["slice", "oven", "friday", "box", "cheese"]},
    {"word": "Taco", "hints": ["shell", "lime", "truck", "fold", "salsa"]},
]
FAULTS = [
    {"word": "Pizza", "slot": 2, "planted": "friday", "replaced": "round",
     "rule": "points_at_one", "tier": "obvious"},
    {"word": "Taco", "slot": 2, "planted": "truck", "replaced": "crunch",
     "rule": "points_at_one", "tier": "subtle"},
]


def change(word, old, new="something"):
    return {"word": word, "old": old, "new": new, "also_fits": []}


class ScoringAReply(unittest.TestCase):

    def score(self, changes, deck=None, faults=None):
        return ev.score(changes, faults or FAULTS, deck or DECK, "Foods")

    def test_a_pass_that_changes_nothing_scores_zero(self):
        r = self.score([])
        self.assertEqual(r["recall"], 0)
        self.assertEqual(r["false_pos"], 0)
        self.assertEqual(r["caught"], 0)

    def test_catching_every_fault_scores_a_hundred(self):
        r = self.score([change("Pizza", "friday"), change("Taco", "truck")])
        self.assertEqual(r["recall"], 100)
        self.assertEqual(r["judged"], 100)
        self.assertEqual(r["false_pos"], 0)

    def test_catching_half_of_them_scores_fifty(self):
        r = self.score([change("Pizza", "friday")])
        self.assertEqual(r["recall"], 50)

    def test_rewriting_everything_is_caught_by_false_positives(self):
        # The failure this whole design exists to expose. Recall alone calls
        # it perfect. It replaced eight good hints to get there.
        every = [change(c["word"], h) for c in DECK for h in c["hints"]]
        r = self.score(every)
        self.assertEqual(r["recall"], 100)
        self.assertEqual(r["false_pos"], 100)

    def test_a_good_hint_rewritten_is_a_false_positive(self):
        r = self.score([change("Pizza", "oven")])
        self.assertEqual(r["recall"], 0)
        self.assertGreater(r["false_pos"], 0)

    def test_the_word_has_to_match_too(self):
        # "friday" is a fault on Pizza. Rewriting a hint of that name on
        # another card is not the same catch.
        r = self.score([change("Taco", "friday")])
        self.assertEqual(r["caught"], 0)

    def test_case_does_not_decide_whether_a_fault_was_caught(self):
        r = self.score([change("Pizza", "FRIDAY")])
        self.assertEqual(r["caught"], 1)

    def test_what_was_missed_is_named(self):
        r = self.score([change("Pizza", "friday")])
        self.assertEqual(r["missed"], ["Taco/truck"])

    def test_tiers_and_rules_are_tallied_separately(self):
        r = self.score([change("Pizza", "friday")])
        self.assertEqual(r["by_tier"]["obvious"], (1, 1))
        self.assertEqual(r["by_tier"]["subtle"], (0, 1))
        self.assertEqual(r["by_rule"]["points_at_one"], (1, 2))


class JudgementIsSeparatedFromTheFilters(unittest.TestCase):
    """The headline must not count faults clean_deck removes by itself."""

    deck = [{"word": "Baseball", "hints": ["mitt", "bases", "dugout",
                                           "peanuts", "innings"]}]
    faults = [{"word": "Baseball", "slot": 1, "bad": "bases",
               "replaced_with": "diamond"}]

    def test_a_mechanical_fault_is_kept_out_of_judged(self):
        # "bases" is a prefix match on "Baseball", so the filter deletes it
        # whatever the model does. It belongs in recall, not in judged.
        r = ev.score([], self.faults, self.deck, "Sports")
        self.assertEqual(r["mechanical_n"], 1)
        self.assertEqual(r["judged_n"], 0)

    def test_judged_ignores_a_mechanical_catch(self):
        r = ev.score([change("Baseball", "bases")], self.faults, self.deck, "Sports")
        self.assertEqual(r["recall"], 100)
        self.assertEqual(r["judged"], 0, "a filter catch must not raise judged%")

    def test_the_four_filters_are_all_recognised(self):
        banned = gen.banned_from_topic("Foods")
        card = ["cone", "waffle", "scoop"]
        self.assertTrue(ev.handled_by_the_filters("  ", "Ice Cream", banned, card))
        self.assertTrue(ev.handled_by_the_filters("food", "Ice Cream", banned, card))
        self.assertTrue(ev.handled_by_the_filters("cream", "Ice Cream", banned, card))
        self.assertTrue(ev.handled_by_the_filters("cones", "Sundae", banned, card))
        self.assertFalse(ev.handled_by_the_filters("sprinkles", "Sundae", banned, card))


class SlicingKeepsTheFaults(unittest.TestCase):
    """--slice makes a run cheaper. It must not make it dishonest."""

    def test_every_fault_carrying_card_survives_a_slice(self):
        deck = [{"word": f"W{i}", "hints": ["a"]} for i in range(20)]
        faults = [{"word": "W17", "slot": 0, "planted": "a", "replaced": "b",
                   "rule": "too_general", "tier": "medium"}]
        kept, kept_faults = ev.take(deck, faults, 3)
        self.assertEqual(len(kept), 3)
        self.assertIn("W17", [c["word"] for c in kept])
        self.assertEqual(kept_faults, faults)

    def test_asking_for_everything_changes_nothing(self):
        kept, faults = ev.take(DECK, FAULTS, 0)
        self.assertEqual(kept, DECK)
        self.assertEqual(faults, FAULTS)


class AgainstTheRealFaultSets(unittest.TestCase):
    """Run the scorer over the files that ship, with a model that cannot err."""

    def oracle(self, entry, key):
        """A reply that rewrites exactly the known faults and nothing else."""
        return [change(f["word"], f.get("planted") or f.get("bad"))
                for f in entry["faults"]]

    def test_a_perfect_pass_scores_a_hundred_on_both_sets(self):
        for name in ("synthetic", "natural"):
            data = json.loads((EVALSETS / f"{name}.json").read_text())
            for category, entry in data.items():
                r = ev.score(self.oracle(entry, name), entry["faults"],
                             entry["dirty_deck"], category)
                self.assertEqual(round(r["recall"]), 100, f"{name} {category}")
                self.assertEqual(round(r["false_pos"]), 0, f"{name} {category}")

    def test_a_pass_that_does_nothing_scores_zero_on_both_sets(self):
        for name in ("synthetic", "natural"):
            data = json.loads((EVALSETS / f"{name}.json").read_text())
            for category, entry in data.items():
                r = ev.score([], entry["faults"], entry["dirty_deck"], category)
                self.assertEqual(r["recall"], 0, f"{name} {category}")

    def test_the_synthetic_set_has_nothing_in_the_mechanical_bucket(self):
        data = json.loads((EVALSETS / "synthetic.json").read_text())
        for category, entry in data.items():
            r = ev.score([], entry["faults"], entry["dirty_deck"], category)
            self.assertEqual(r["mechanical_n"], 0, f"{category}")
            self.assertEqual(r["judged_n"], len(entry["faults"]))

    def test_rewriting_every_hint_is_punished_on_the_real_decks(self):
        data = json.loads((EVALSETS / "synthetic.json").read_text())
        entry = data["Foods"]
        every = [change(c["word"], h)
                 for c in entry["dirty_deck"] for h in c["hints"]]
        r = ev.score(every, entry["faults"], entry["dirty_deck"], "Foods")
        self.assertEqual(round(r["recall"]), 100)
        self.assertEqual(round(r["false_pos"]), 100)


if __name__ == "__main__":
    unittest.main()
