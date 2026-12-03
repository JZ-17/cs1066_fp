"""Tests for the deck generator.

No model is called here. Everything below is a fact about the code, checkable
in milliseconds, and none of it depends on an API key or the weather at
Google. The parts that DO need a model are measured separately by
prompt_bench.py, which scores prompts against a deck with planted faults.

The split matters. Prompt quality is a measurement with error bars. Whether
"board" is dropped as a hint for Cutting Board is not: it either happens or
the code is broken.

    python3 -m unittest test_deck_generator -v
"""

import csv
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import deck_generator as gen

HERE = Path(__file__).parent
PROMPTS_TS = HERE.parent / "supabase" / "functions" / "generate-deck" / "prompts.ts"


class TestStem(unittest.TestCase):
    """The stemmer only has to be good enough to catch echoes of the answer."""

    def test_collapses_plurals(self):
        self.assertEqual(gen.stem("boards"), gen.stem("board"))

    def test_collapses_the_plural_of_a_word_ending_in_e(self):
        # These all used to split. "cones" lost the e as well as the s and
        # stemmed to "con", so it no longer matched "cone", and the duplicate
        # check let the pair through. Most English nouns end in e, so this
        # was the common case rather than an edge one.
        for one, many in [("cone", "cones"), ("plate", "plates"),
                          ("bike", "bikes"), ("horse", "horses"),
                          ("house", "houses")]:
            self.assertEqual(gen.stem(one), gen.stem(many), f"{one}/{many}")

    def test_collapses_a_real_es_plural_too(self):
        # The fix above must not break the plurals that really do take -es.
        for one, many in [("box", "boxes"), ("dish", "dishes"),
                          ("glass", "glasses"), ("potato", "potatoes")]:
            self.assertEqual(gen.stem(one), gen.stem(many), f"{one}/{many}")

    def test_a_doubled_s_is_part_of_the_word(self):
        # Stripping it would split "glass" from "glasses" all over again.
        self.assertEqual(gen.stem("glass"), "glass")

    def test_brings_related_forms_close_enough_to_match(self):
        # The stems need not be equal. echoes_word compares by containment,
        # so "microwav" inside "microwave" is a catch. Asserting equality
        # here would be testing the stemmer's internals rather than the
        # behaviour anything depends on.
        self.assertTrue(gen.echoes_word("microwaving", "microwave"))
        self.assertTrue(gen.echoes_word("knives", "knife rack"))

    def test_strips_case_and_punctuation(self):
        self.assertEqual(gen.stem("  Oven-Mitt! "), gen.stem("ovenmitt"))

    def test_leaves_short_words_alone(self):
        # Stripping "s" from "gas" or "bus" would do more harm than good.
        self.assertEqual(gen.stem("gas"), "gas")
        self.assertEqual(gen.stem("bus"), "bus")


class TestBannedFromTopic(unittest.TestCase):
    """A hint may not simply restate the category the imposter already has."""

    def test_takes_each_word_of_the_topic(self):
        banned = gen.banned_from_topic("breakfast foods")
        self.assertIn(gen.stem("breakfast"), banned)
        self.assertIn(gen.stem("food"), banned)

    def test_ignores_joining_words(self):
        banned = gen.banned_from_topic("things in a kitchen")
        self.assertNotIn("in", banned)
        self.assertNotIn("a", banned)
        self.assertIn(gen.stem("kitchen"), banned)

    def test_ignores_joining_words_long_enough_to_survive_the_length_check(self):
        # "in" and "a" are dropped for being short, so the test above passes
        # with STOP_WORDS deleted entirely. These are the words that need the
        # list: banning "the" would throw away a hint for naming it.
        banned = gen.banned_from_topic("the best food for a party")
        for word in ("the", "and", "for"):
            self.assertNotIn(word, banned, f"{word!r} should not be banned")
        self.assertIn(gen.stem("party"), banned)

    def test_bans_a_multi_word_topic_said_in_one_breath(self):
        # A hint of "ice cream" for a deck about ice cream restates the whole
        # category, not just a word of it, and neither word alone catches it.
        banned = gen.banned_from_topic("ice cream")
        self.assertIn(gen.stem("ice cream"), banned)

    def test_plural_and_singular_are_the_same_word(self):
        banned = gen.banned_from_topic("sharks")
        self.assertIn(gen.stem("shark"), banned)

    def test_empty_topic_bans_nothing(self):
        self.assertEqual(gen.banned_from_topic(""), set())


class TestEchoesWord(unittest.TestCase):
    """The failure the repair pass is worst at spotting, and code is best at."""

    def test_catches_a_word_of_the_answer(self):
        self.assertTrue(gen.echoes_word("board", "cutting board"))
        self.assertTrue(gen.echoes_word("oven mitt", "oven"))

    def test_catches_a_stem_of_the_answer(self):
        self.assertTrue(gen.echoes_word("microwaving", "microwave"))
        self.assertTrue(gen.echoes_word("boards", "cutting board"))

    def test_leaves_unrelated_hints_alone(self):
        self.assertFalse(gen.echoes_word("grease", "frying pan"))
        self.assertFalse(gen.echoes_word("magnet", "refrigerator"))
        self.assertFalse(gen.echoes_word("knuckles", "grater"))

    def test_a_hint_naming_another_card_is_fine(self):
        # "cutting board" is a good hint for Knife. It is only banned on its
        # own card, which is the whole point of checking against the answer
        # rather than against the deck.
        self.assertFalse(gen.echoes_word("cutting board", "knife"))


class TestCleanDeck(unittest.TestCase):

    def deck(self, hints):
        return [{"word": "toaster", "hints": hints}]

    def test_keeps_a_good_card_untouched(self):
        cleaned, dropped = gen.clean_deck(
            self.deck(["crumbs", "pop", "slot", "lever", "bagel"]), "kitchen things"
        )
        self.assertEqual(cleaned[0]["hints"], ["crumbs", "pop", "slot", "lever", "bagel"])
        self.assertEqual(sum(dropped.values()), 0)

    def test_drops_blanks_and_whitespace(self):
        cleaned, dropped = gen.clean_deck(
            self.deck(["crumbs", "", "   ", "\t", "pop"]), "kitchen things"
        )
        self.assertEqual(cleaned[0]["hints"], ["crumbs", "pop"])
        self.assertEqual(dropped["blank"], 3)

    def test_drops_hints_that_restate_the_category(self):
        cleaned, dropped = gen.clean_deck(
            self.deck(["crumbs", "breakfast", "pop"]), "breakfast foods"
        )
        self.assertNotIn("breakfast", cleaned[0]["hints"])
        self.assertEqual(dropped["restates_category"], 1)

    def test_drops_hints_that_echo_the_answer(self):
        deck = [{"word": "cutting board", "hints": ["wood", "board", "knife"]}]
        cleaned, dropped = gen.clean_deck(deck, "kitchen things")
        self.assertEqual(cleaned[0]["hints"], ["wood", "knife"])
        self.assertEqual(dropped["echoes_word"], 1)

    def test_drops_a_repeat_within_a_card(self):
        cleaned, dropped = gen.clean_deck(
            self.deck(["crumbs", "pop", "crumb"]), "kitchen things"
        )
        self.assertEqual(dropped["duplicate"], 1)
        self.assertEqual(len(cleaned[0]["hints"]), 2)

    def test_a_repeat_across_cards_is_kept(self):
        # Sharing hints is the defence, not a fault. An imposter holding a
        # hint that fits four cards cannot narrow it down.
        deck = [
            {"word": "whisk", "hints": ["metal", "bowl"]},
            {"word": "tongs", "hints": ["metal", "grip"]},
        ]
        cleaned, _ = gen.clean_deck(deck, "kitchen things")
        self.assertIn("metal", cleaned[0]["hints"])
        self.assertIn("metal", cleaned[1]["hints"])

    def test_a_card_with_no_usable_hint_is_dropped(self):
        cleaned, _ = gen.clean_deck(self.deck(["", "  "]), "kitchen things")
        self.assertEqual(cleaned, [])

    def test_duplicate_words_are_dropped(self):
        deck = [
            {"word": "toaster", "hints": ["crumbs"]},
            {"word": "Toasters", "hints": ["pop"]},
        ]
        cleaned, _ = gen.clean_deck(deck, "kitchen things")
        self.assertEqual(len(cleaned), 1)

    def test_never_returns_more_than_five_hints(self):
        cleaned, _ = gen.clean_deck(
            self.deck(["a1", "b2", "c3", "d4", "e5", "f6", "g7"]), "kitchen things"
        )
        self.assertEqual(len(cleaned[0]["hints"]), gen.HINTS_PER_WORD)

    def test_survives_junk_from_the_model(self):
        # A model that returns the wrong shape should cost a card, not a run.
        deck = [{"word": "toaster"}, {"hints": ["x"]}, {}, {"word": "", "hints": ["y"]}]
        cleaned, _ = gen.clean_deck(deck, "kitchen things")
        self.assertEqual(cleaned, [])


class TestWriteCsv(unittest.TestCase):

    def rows_from(self, deck):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "deck.csv"
            gen.write_csv(deck, path)
            with open(path, newline="", encoding="utf-8") as f:
                return list(csv.reader(f))

    def test_header_names_every_hint_column(self):
        header = self.rows_from([])[0]
        self.assertEqual(header[0], "word")
        self.assertEqual(len(header), gen.HINTS_PER_WORD + 1)

    def test_writes_a_row_per_card(self):
        rows = self.rows_from([
            {"word": "toaster", "hints": ["a", "b", "c", "d", "e"]},
            {"word": "kettle", "hints": ["f", "g", "h", "i", "j"]},
        ])
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[1][0], "toaster")

    def test_pads_a_short_card(self):
        # Cards may now have fewer than five hints, and the CSV has to stay
        # rectangular or nothing will read it.
        rows = self.rows_from([{"word": "toaster", "hints": ["a", "b"]}])
        self.assertEqual(len(rows[1]), gen.HINTS_PER_WORD + 1)
        self.assertEqual(rows[1], ["toaster", "a", "b", "", "", ""])

    def test_truncates_an_overlong_card(self):
        rows = self.rows_from([{"word": "x", "hints": list("abcdefgh")}])
        self.assertEqual(len(rows[1]), gen.HINTS_PER_WORD + 1)

    def test_handles_commas_and_quotes(self):
        rows = self.rows_from([{"word": 'he said "hi", loudly', "hints": ["a,b"]}])
        self.assertEqual(rows[1][0], 'he said "hi", loudly')
        self.assertEqual(rows[1][1], "a,b")


class TestPrompts(unittest.TestCase):

    def test_build_prompt_carries_the_request(self):
        prompt = gen.build_deck.__doc__ or ""
        self.assertIn("Step 1", prompt)

    def test_the_rulebook_reaches_both_prompts(self):
        # The thing that writes hints and the thing that judges them have to
        # work from the same rules, or the second rejects what the first was
        # told to produce. Checking the assembled text rather than the source
        # that builds it, because that is what the model actually receives.
        rulebook_opening = gen.HINT_RULES.split("\n")[0]
        self.assertIn(rulebook_opening, gen.REPAIR_PROMPT_BODY)

        source = (HERE / "deck_generator.py").read_text()
        build = source[source.index("def build_deck"):source.index("REPAIR_PROMPT_BODY")]
        self.assertIn("HINT_RULES", build, "the build prompt lost the rulebook")

    def test_the_repair_prompt_is_shared_not_copied(self):
        # eval_repair.py scores REPAIR_PROMPT_BODY. If repair_hints built its
        # own string instead, the score would stop describing what ships.
        source = (HERE / "deck_generator.py").read_text()
        body = source[source.index("def repair_hints"):]
        self.assertIn("REPAIR_PROMPT_BODY", body)

    def test_every_reason_code_is_explained_in_the_rulebook(self):
        # A code the prompt never describes is a label the model will apply
        # at random.
        described = {
            "gives_it_away": "GIVES IT AWAY",
            "points_at_one": "POINTS AT ONE WORD ONLY",
            "part_of_answer": "PART OF THE ANSWER",
            "same_as_another": "SAYS THE SAME AS ANOTHER HINT",
            "too_obscure": "TOO OBSCURE",
            "description": "IT IS A DESCRIPTION",
            "too_general": "TOO GENERAL",
            "format": "one or two lowercase words",
        }
        for code in gen.REASON_CODES:
            self.assertIn(code, described, f"{code} has no matching rule")
            self.assertIn(described[code], gen.HINT_RULES, f"{code} is not in the rulebook")

    def test_word_count_bounds_are_sane(self):
        self.assertGreaterEqual(gen.MIN_WORDS, 1)
        self.assertLessEqual(gen.MAX_WORDS, 100)
        self.assertLess(gen.MIN_WORDS, gen.MAX_WORDS)


class TestNoDriftFromTheDeployedCopy(unittest.TestCase):
    """The prompts exist twice, in Python and in TypeScript.

    Two copies of one rulebook drift. When they do, a deck made on a laptop
    stops matching a deck made in the app, and the difference is invisible
    until someone reads both. These tests fail the moment they disagree.
    """

    @classmethod
    def setUpClass(cls):
        cls.ts = PROMPTS_TS.read_text() if PROMPTS_TS.exists() else None

    def test_the_typescript_copy_is_where_it_should_be(self):
        self.assertIsNotNone(self.ts, f"expected a copy of the prompts at {PROMPTS_TS}")

    def test_both_copies_name_the_same_number_of_rules(self):
        self.assertIn("Seven ways a hint fails", gen.HINT_RULES)
        self.assertIn("Seven ways a hint fails", self.ts)

    def test_both_copies_list_the_same_reason_codes(self):
        ts_codes = re.findall(r'"([a-z_]+)",', self.ts[self.ts.index("REASON_CODES"):])
        self.assertEqual(set(gen.REASON_CODES), set(ts_codes[: len(gen.REASON_CODES)]))

    def test_both_copies_use_the_same_worked_examples(self):
        # These are the examples the calibration rests on. Losing one from a
        # copy quietly changes what that copy considers acceptable.
        # Some live in the rulebook and some in the repair prompt, so compare
        # whole files rather than one constant.
        python_source = (HERE / "deck_generator.py").read_text()
        for example in ["messi", "tuesday", "peloton", "knuckles", "smoothie"]:
            self.assertIn(example, python_source, f"{example} missing from Python")
            self.assertIn(example, self.ts, f"{example} missing from TypeScript")

    def test_both_copies_agree_on_hints_per_word(self):
        match = re.search(r"HINTS_PER_WORD\s*=\s*(\d+)", self.ts)
        self.assertIsNotNone(match)
        self.assertEqual(int(match.group(1)), gen.HINTS_PER_WORD)

class TheTwoFiltersAgree(unittest.TestCase):
    """Run the deployed TypeScript filters and compare them with Python.

    The drift tests above compare the two rulebooks as text, which catches a
    prompt edited on one side only. They do not run anything, so they said
    nothing when the Python stemmer was fixed and the TypeScript copy was
    left with the old cone/cones bug. A deck generated on the server would
    have been filtered by different rules than every test here assumes.

    This extracts the functions straight out of index.ts and runs them, so
    the claim is about behaviour rather than about two files looking alike.
    """

    INDEX_TS = Path(__file__).parent.parent / "supabase" / "functions" / "generate-deck" / "index.ts"

    # Words chosen to land on each branch: -e plurals, true -es plurals, a
    # doubled s, the -ves rule, short words the length guard protects, and
    # the irregulars nothing is expected to collapse.
    TRICKY = [
        "cone", "cones", "plate", "plates", "horse", "horses", "house",
        "houses", "box", "boxes", "dish", "dishes", "glass", "glasses",
        "potato", "potatoes", "knife", "knives", "shelf", "shelves",
        "board", "boards", "running", "run", "mouse", "mice", "gas", "bus",
        "baseball", "bases", "racing", "track", "microwave", "microwaving",
        "", "  ", "Oven-Mitt!", "ice cream",
    ]

    @classmethod
    def setUpClass(cls):
        cls.node = shutil.which("node")
        cls.corpus = list(cls.TRICKY)
        # Every shipped word and hint as well, so the comparison runs over
        # real input and not only the cases someone thought to list.
        app = Path(__file__).parent.parent / "imposter_app" / "Imposter"
        card = re.compile(
            r'Card\(\s*word:\s*"((?:[^"\\]|\\.)*)"\s*,\s*hints:\s*\[([^\]]*)\]',
            re.DOTALL,
        )
        hint = re.compile(r'"((?:[^"\\]|\\.)*)"')
        for name in ("DeckFoods", "DeckSports", "DeckAnimals"):
            source = (app / f"{name}.swift").read_text()
            for word, hints in card.findall(source):
                cls.corpus.append(word)
                cls.corpus += hint.findall(hints)

    def run_typescript(self, words):
        """Pull stem() out of index.ts and run it on this list of words."""
        source = self.INDEX_TS.read_text()
        match = re.search(r"^function stem\b.*?^}", source, re.S | re.M)
        self.assertIsNotNone(match, "no stem() in index.ts")
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / "probe.ts"
            script.write_text(
                match.group(0)
                + "\nconst words = JSON.parse(process.argv[2]);"
                + "\nconsole.log(JSON.stringify(words.map((w: string) => stem(w))));\n"
            )
            result = subprocess.run(
                [self.node, "--experimental-strip-types", str(script),
                 json.dumps(words)],
                capture_output=True, text=True,
            )
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout.strip().splitlines()[-1])

    def test_both_stemmers_give_the_same_answer(self):
        if not self.node:
            self.skipTest("node is not installed")
        words = self.corpus
        theirs = self.run_typescript(words)
        mine = [gen.stem(w) for w in words]
        disagreements = sorted({
            f"{w!r}: python {a!r} vs typescript {b!r}"
            for w, a, b in zip(words, mine, theirs) if a != b
        })
        self.assertEqual(
            disagreements, [],
            "the server filters hints differently than every test here assumes",
        )



if __name__ == "__main__":
    unittest.main()
