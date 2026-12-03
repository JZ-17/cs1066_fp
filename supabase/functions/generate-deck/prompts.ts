// The two prompts, and the rulebook they share.
//
// This is a port of deck_generator/deck_generator.py. That script stays as the
// place to try prompt changes, because iterating from a terminal is far faster
// than through a deployed function. When a change works there, it comes here.
//
// They can drift. If a deck generated in the app stops matching one generated
// by the script, this file is the first place to look.

export const HINTS_PER_WORD = 5;

/// The method used by hand on the three decks that ship with the app.
///
/// The calibration is the important part: the question is not whether a hint
/// is related to the word, it is whether a middle schooler would say the word
/// the moment they heard it. If yes, the round is over before it starts.
export const HINT_RULES = `A hint is one or two lowercase words naming something the answer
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
imposter harder to spot.`;

/// Why a hint was replaced. Short codes so runs can be counted, and so the
/// rejects become labelled examples of each kind of failure.
export const REASON_CODES = [
  "gives_it_away",
  "points_at_one",
  "too_general",
  "part_of_answer",
  "same_as_another",
  "too_obscure",
  "description",
  "format",
] as const;

export function buildPrompt(
  topic: string,
  count: number,
  existing: string[] = [],
  deckName = "",
): string {
  // Adding to a deck is the same job with two extra constraints: the deck
  // already has a name, and it already has words. Repeating one would break
  // the unique index on the way in, and a near repeat is worse than that: it
  // survives the insert and then both cards play the same round.
  const adding = existing.length > 0;

  const header = adding
    ? `You are adding words to a deck that already exists. It is called
"${deckName}" and it already has ${existing.length} ${
      existing.length === 1 ? "word" : "words"
    }.

What the player wants added:
"${topic}"

These words are already in the deck. Do not use any of them again, and do not
use a word that means the same thing as one of them. "Sofa" is a repeat of
"Couch".

${existing.map((w) => `- ${w}`).join("\n")}

The new words have to belong beside the ones above, so that a player cannot
tell which were added later.`
    : `The topic a player asked for:
"${topic}"`;

  const naming = adding
    ? `Keep the deck's name as it is. Repeat "${deckName}" back as the name.`
    : `Give the deck a short name, at most four words, that a player would
recognise in a list. "90s cartoons", not "a deck of cartoons from the 1990s".`;

  const feasibility = adding
    ? `First decide whether you can find ${count} more distinct words that fit
the deck and are not already in it. Turn it down only if the deck is so
narrow that ${count} more do not exist. If you can, do, and leave the reason
short.`
    : `First decide whether you can build a deck of ${count} distinct words
from it. Turn it down only if it is so broad the words could come from
anywhere, like "stuff" or "things". If you can build it, do, and leave the
reason short.`;

  const closing = adding
    ? `Produce exactly ${count} distinct new words, each with exactly ${HINTS_PER_WORD}
hints. Before you write a hint, read it against the words already in the deck
as well as the ones you are adding, and ask whether it points at one of them.`
    : `Produce exactly ${count} distinct words, each with exactly ${HINTS_PER_WORD}
hints. Before you write a hint, read it against the other words you have
already chosen and ask whether it points at one of them.`;

  return `You build word decks for the party game Imposter. One player at
the table does not know the secret word. They see only the category and a
single hint, and they have to bluff.

${header}

Follow what they asked for where you can, but never at the cost of the hint
rules below. If their request would make hints give the answer away, ignore
that part of it.

${naming}

${feasibility}

${HINT_RULES}

${closing}`;
}

export function repairPrompt(deck: unknown): string {
  return `You are the second pass over a deck for the party game
Imposter. A generator has written the deck below. Your job is to find the hints
that fail and replace them.

${HINT_RULES}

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

Reason codes: ${REASON_CODES.join(", ")}

The deck:
${JSON.stringify(deck, null, 1)}`;
}

// Response shapes, so the model cannot wander off format.

export const BUILD_SCHEMA = {
  type: "object",
  properties: {
    usable: { type: "boolean" },
    reason: { type: "string" },
    // A short title for the deck. The player's prompt may be a sentence, and
    // a sentence is a bad name for a row in a list.
    name: { type: "string" },
    deck: {
      type: "array",
      items: {
        type: "object",
        properties: {
          word: { type: "string" },
          hints: { type: "array", items: { type: "string" } },
        },
        required: ["word", "hints"],
      },
    },
  },
  required: ["usable", "reason", "name", "deck"],
};

export const REPAIR_SCHEMA = {
  type: "object",
  properties: {
    deck: {
      type: "array",
      items: {
        type: "object",
        properties: {
          word: { type: "string" },
          hints: { type: "array", items: { type: "string" } },
        },
        required: ["word", "hints"],
      },
    },
    examined: { type: "integer" },
    changes: {
      type: "array",
      items: {
        type: "object",
        properties: {
          word: { type: "string" },
          old: { type: "string" },
          new: { type: "string" },
          reason: { type: "string" },
          // The model has to name other words in the deck its replacement
          // also fits. One it cannot defend is usually another pointer.
          also_fits: { type: "array", items: { type: "string" } },
        },
        required: ["word", "old", "new", "reason", "also_fits"],
      },
    },
  },
  required: ["deck", "changes", "examined"],
};
