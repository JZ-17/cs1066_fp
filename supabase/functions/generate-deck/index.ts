// Generates a deck and writes it to the database.
//
// This exists so the Gemini key never ships inside the app. Anyone can unzip
// an .ipa and pull strings out of the binary, and then they are spending the
// project's quota. The key lives here as a secret instead, and the app only
// ever asks this function for a deck.
//
// It also enforces the daily cap. A check in Swift would stop honest players
// and nobody else, because the same publishable key that the app uses can be
// pointed at this endpoint by hand.

import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  BUILD_SCHEMA,
  buildPrompt,
  HINTS_PER_WORD,
  REPAIR_SCHEMA,
  repairPrompt,
} from "./prompts.ts";

// Google meters tokens and applies its limits PER PROJECT, not per key. So
// there are three separate things to defend against, and they are not the
// same thing:
//
//   1. one player spending everything        -> per user token budget
//   2. one player making many tiny requests  -> per user request count
//   3. all players together exhausting the   -> project wide circuit breaker
//      project's requests per day
//
// Without the third, the first player to hit Google's limit gets a raw 429
// and so does everyone after them, with nothing explaining why.
const num = (name: string, fallback: number) =>
  Number(Deno.env.get(name) ?? fallback);

// 35,000 is roughly four decks of 100 words, or many more small ones. A
// full deck costs about 9,000 tokens: the repair pass sends the whole deck
// and gets the whole deck back, so it is the expensive half, not the build.
//
// "Daily" here is a rolling 24 hours, not a calendar day. A player who runs
// out at 9pm gets their budget back gradually through the next evening
// rather than all at once at midnight, and nobody can spend two budgets by
// generating either side of a date line.
const USER_DAILY_TOKENS = num("USER_DAILY_TOKENS", 35_000);
const USER_DAILY_RUNS = num("USER_DAILY_RUNS", 6);
const PROJECT_DAILY_RUNS = num("PROJECT_DAILY_RUNS", 200);

// Two calls have to finish inside the platform's 150s ceiling, with room to
// spare for the database writes afterwards.
const CALL_TIMEOUT_MS = num("CALL_TIMEOUT_MS", 45_000);
const MODEL_ATTEMPTS = num("MODEL_ATTEMPTS", 2);

const MAX_WORDS = 100;
const MIN_WORDS = 1;
// A list, not a single model, because free tier models go overloaded and
// come back without warning. Measured latencies when this was written:
// flash-lite answered in 2s, 3.6-flash in 13s, 3.8-flash was returning 503
// and 3.7-flash was not answering at all.
//
// Best first, cheapest last. A model that answers 503 is skipped immediately
// rather than retried, so leading with one that is often overloaded costs
// about three seconds rather than ten.
const MODELS = (Deno.env.get("GEMINI_MODELS") ??
  "gemini-3.8-flash,gemini-3.1-flash-lite,gemini-3.6-flash,gemini-3.5-flash")
  .split(",").map((m) => m.trim()).filter(Boolean);

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

function reply(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

interface Card {
  word: string;
  hints: string[];
}

/// One call to Gemini, with the reply constrained to a schema.
///
/// Constraining the shape is both faster and far more reliable than asking for
/// JSON and hoping. Without it a refusal or a chatty preamble becomes a parse
/// error halfway through a paid request.
interface Usage {
  input: number;
  output: number;
  total: number;
}

/// Thrown when Google itself rate limits us, so it can be told apart from a
/// generator that simply broke.
class RateLimited extends Error {}

/// The model is up but busy. Worth waiting a moment for, unlike a bad prompt.
class ModelBusy extends Error {}

/// Retries the calls that are worth retrying.
///
/// A 503 means the model is overloaded, which is common on the free tier and
/// usually clears in seconds. A 400 means the request is wrong and will be
/// wrong next time too, so it is thrown straight through.
async function askWithRetry(
  apiKey: string,
  prompt: string,
  schema: unknown,
  models: string[],
  thinking: string,
): Promise<{ data: Record<string, unknown>; usage: Usage }> {
  let last: Error = new Error("never attempted");

  // Walk the list. Moving to the next model beats waiting out an overload on
  // this one, because a busy model tends to stay busy for minutes.
  for (const model of models) {
    for (let attempt = 0; attempt < MODEL_ATTEMPTS; attempt++) {
      try {
        return await ask(apiKey, prompt, schema, model, thinking);
      } catch (error) {
        last = error as Error;

        // Overloaded means ask someone else. Retrying the same busy model
        // just spends the caller's patience: an overload lasts minutes, not
        // milliseconds, which is why the first model in the list can be one
        // that is often down without costing much.
        if (error instanceof ModelBusy) break;

        // A timeout might be this one request. Worth one more go before
        // moving on, since the next model may be slower anyway.
        if (!(error as Error).message.includes("did not answer within")) throw error;
        if (attempt < MODEL_ATTEMPTS - 1) {
          await new Promise((r) => setTimeout(r, 800));
        }
      }
    }
  }
  throw last;
}

async function ask(
  apiKey: string,
  prompt: string,
  schema: unknown,
  model: string,
  thinking: string,
): Promise<{ data: Record<string, unknown>; usage: Usage }> {
  const url =
    `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`;

  // Fail fast rather than sitting there until the platform kills the whole
  // function at 150 seconds, which returns a 504 and tells nobody anything.
  const abort = new AbortController();
  const timer = setTimeout(() => abort.abort(), CALL_TIMEOUT_MS);

  let response: Response;
  try {
    response = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-goog-api-key": apiKey },
      signal: abort.signal,
      body: JSON.stringify({
        contents: [{ parts: [{ text: prompt }] }],
        generationConfig: {
          responseMimeType: "application/json",
          responseSchema: schema,
          // Both prompts are long and precise, so there is little for the
          // model to work out. Left unset, a 3.x model thinks for as long as
          // it likes and the request outlives the function.
          thinkingConfig: { thinkingLevel: thinking },
        },
      }),
    });
  } catch (error) {
    if (abort.signal.aborted) {
      throw new Error(`the model did not answer within ${CALL_TIMEOUT_MS / 1000}s`);
    }
    throw error;
  } finally {
    clearTimeout(timer);
  }

  if (response.status === 429) {
    throw new RateLimited(await response.text());
  }
  if (response.status === 503 || response.status === 500 || response.status === 502) {
    throw new ModelBusy(await response.text());
  }
  if (!response.ok) {
    throw new Error(`model returned ${response.status}: ${await response.text()}`);
  }

  const payload = await response.json();
  const text = payload?.candidates?.[0]?.content?.parts?.[0]?.text;
  if (!text) throw new Error("model returned no content");

  // usageMetadata is what Google actually billed, rather than an estimate.
  const meta = payload?.usageMetadata ?? {};
  const usage: Usage = {
    input: Number(meta.promptTokenCount ?? 0),
    output: Number(meta.candidatesTokenCount ?? 0),
    total: Number(meta.totalTokenCount ?? 0),
  };

  return { data: JSON.parse(text), usage };
}

/// The same rule the database enforces, applied before the insert.
///
/// A batch insert is one transaction, so a single bad card would lose all 99
/// good ones. Dropping the bad card is better than losing the deck.
/// Counts what the filter threw away on the last deck, so the model's own
/// output can be judged rather than only the cleaned up result.
const dropped = { restatedCategory: 0, duplicate: 0, blank: 0, echoesWord: 0 };

function usableHints(hints: unknown, banned: Set<string>, word: string): string[] {
  if (!Array.isArray(hints)) return [];

  const seen = new Set<string>();
  return hints
    .filter((h): h is string => typeof h === "string")
    .map((h) => h.trim())
    .filter((h) => {
      if (h.length === 0) { dropped.blank++; return false; }
      const key = normalise(h);
      // A hint that just restates the category tells the imposter nothing,
      // because they are handed the category to begin with.
      if (banned.has(key)) { dropped.restatedCategory++; return false; }
      // Sharing a stem with the answer is the giveaway the model is worst at
      // spotting, and the easiest thing here to be sure about.
      if (echoesTheWord(h, word)) { dropped.echoesWord++; return false; }
      // The same hint twice on one card is four hints wearing five hats.
      if (seen.has(key)) { dropped.duplicate++; return false; }
      seen.add(key);
      return true;
    })
    .slice(0, HINTS_PER_WORD);
}

/// Does the hint share a word or a stem with its own answer?
///
/// "board" for Cutting Board, "oven mitt" for Oven, "microwaving" for
/// Microwave. The benchmark showed the repair pass misses these perhaps a
/// third of the time, and there is no reason to spend a model call on a
/// question string comparison answers exactly.
function echoesTheWord(hint: string, word: string): boolean {
  const wordStems = word.split(/[^a-zA-Z0-9]+/).map(stem).filter((w) => w.length > 2);
  const hintStems = hint.split(/[^a-zA-Z0-9]+/).map(stem).filter((w) => w.length > 2);

  // Prefix, not substring. "rac" from Racing sits inside "track" by accident,
  // and flagging that rejects a good hint. A real echo shares the start of
  // the word: "bas" of Baseball, "microwav" of Microwave.
  return hintStems.some((h) =>
    wordStems.some((w) => h === w || h.startsWith(w) || w.startsWith(h))
  );
}

/// Crude stemmer. Enough to collapse microwave/microwaving and board/boards.
function stem(text: string): string {
  const w = text.toLowerCase().replace(/[^a-z]/g, "");
  // knives -> knife, shelves -> shelf. Ordinary words that would otherwise
  // slip past, and one line to catch.
  if (w.length > 4 && w.endsWith("ves")) return w.slice(0, -3) + "f";
  // "boxes" -> "box", but "cones" -> "cone", not "con". Only -ch, -sh, -ss,
  // -x, -z and -o take a true -es plural. Everywhere else the e belongs to
  // the word and the s alone is the plural. Stripping both split every -e
  // word from its own plural, so the duplicate check walked past cone/cones.
  if (w.length > 4 && w.endsWith("es")) {
    const root = w.slice(0, -2);
    return /(?:ss|ch|sh|x|z|o)$/.test(root) ? root : w.slice(0, -1);
  }
  for (const suffix of ["ing", "ers", "er", "s"]) {
    if (w.length > 4 && w.endsWith(suffix)) {
      // "glass" keeps both: stripping one s split it from "glasses".
      if (suffix === "s" && w.endsWith("ss")) break;
      return w.slice(0, -suffix.length);
    }
  }
  return w;
}

/// Lowercase and de-pluralise, so "Foods" and "food" collapse together.
function normalise(text: string): string {
  return stem(text.trim());
}

/// Words a hint is not allowed to be, taken from the topic itself.
///
/// Asking the model not to do this was not enough. It still wrote "breakfast"
/// on two cards of a breakfast deck, which is why this is a check rather than
/// another line in the prompt. A rule in a prompt is a request. This is not.
function bannedHints(topic: string): Set<string> {
  const stop = new Set(["a", "an", "the", "of", "and", "or", "in", "on", "for"]);
  const banned = new Set<string>();

  for (const word of topic.split(/[^a-zA-Z0-9]+/)) {
    const key = normalise(word);
    if (key.length > 2 && !stop.has(key)) banned.add(key);
  }
  // The whole topic too, for a single word topic like "sharks".
  const whole = normalise(topic);
  if (whole.length > 2) banned.add(whole);

  return banned;
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: CORS });

  const geminiKey = Deno.env.get("GEMINI_API_KEY");
  if (!geminiKey) return reply({ error: "The generator is not configured." }, 500);

  // Who is asking. The caller's token is forwarded so auth.uid() resolves to
  // them, rather than trusting an id sent in the body.
  const authHeader = request.headers.get("Authorization");
  if (!authHeader) return reply({ error: "Not signed in." }, 401);

  const asCaller = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: authHeader } } },
  );

  const { data: userData, error: userError } = await asCaller.auth.getUser();
  if (userError || !userData?.user) return reply({ error: "Not signed in." }, 401);
  const ownerId = userData.user.id;

  let topic = "";
  let count = 0;
  let intoDeck = "";
  let modelOverride = "";
  let thinkingOverride = "";
  let repairOnly: Card[] = [];
  try {
    const body = await request.json();
    topic = String(body.topic ?? "").trim();
    count = Number(body.count ?? 0);
    // Present when adding words to a deck that already exists.
    if (typeof body.deck_id === "string" && body.deck_id) intoDeck = body.deck_id;
    // Lets a caller pin the model, for comparing one against another.
    if (typeof body.model === "string" && body.model) modelOverride = body.model;
    if (typeof body.thinking === "string" && body.thinking) thinkingOverride = body.thinking;
    if (Array.isArray(body.repair)) repairOnly = body.repair as Card[];
  } catch {
    return reply({ error: "Bad request." }, 400);
  }

  // Run only the repair pass, on a deck supplied by the caller.
  //
  // Generation is noisy enough to drown out any difference the repair prompt
  // makes, so comparing two versions of it needs the input held still. This
  // writes nothing and returns before the generation path begins, so none of
  // the checks below are skipped: there is simply no generation to check.
  if (repairOnly.length > 0) {
    // Off unless explicitly enabled. This path spends the project's tokens
    // and, because it writes nothing, never reaches the quota checks below.
    // That is fine for a bench run by hand and wrong for something anyone
    // holding the publishable key can reach.
    if (Deno.env.get("DEV_TOOLS") !== "1") {
      return reply({ error: "Not available." }, 404);
    }
    try {
      const out = await askWithRetry(
        geminiKey,
        repairPrompt(repairOnly),
        REPAIR_SCHEMA,
        modelOverride ? [modelOverride] : MODELS,
        thinkingOverride || "low",
      );
      return reply({
        deck: out.data.deck,
        changes: out.data.changes,
        examined: out.data.examined,
        tokens: out.usage,
      });
    } catch (error) {
      return reply({ error: (error as Error).message }, 502);
    }
  }

  if (!topic) return reply({ error: "Pick a topic first." }, 400);
  if (topic.length > 200) return reply({ error: "That topic is too long." }, 400);
  if (!Number.isInteger(count) || count < MIN_WORDS || count > MAX_WORDS) {
    return reply({ error: `Ask for between ${MIN_WORDS} and ${MAX_WORDS} words.` }, 400);
  }

  // Writes happen with the service key so the function can log a generation
  // the player is not allowed to write themselves.
  const asService = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  // Adding to a deck that already exists.
  //
  // Checked before any token is spent, and checked here rather than trusting
  // the app: deck_id arrives from the client, so ownership is a question the
  // server has to answer. Reading with the caller's own client would do it
  // through RLS, but then a missing deck and someone else's deck look the
  // same, and the player gets the wrong sentence.
  let existingWords: string[] = [];
  let existingDeckName = "";
  let nextPosition = 0;
  if (intoDeck) {
    const { data: deck, error: deckLookup } = await asService
      .from("decks")
      .select("id, name, topic, owner_id")
      .eq("id", intoDeck)
      .maybeSingle();

    if (deckLookup) {
      return reply({ error: `Could not read that deck: ${deckLookup.message}` }, 500);
    }
    if (!deck) return reply({ error: "That deck no longer exists." }, 404);
    if (deck.owner_id !== ownerId) {
      // Same answer as a missing deck on purpose. Telling the caller that a
      // deck exists but belongs to someone else is a fact they did not have.
      return reply({ error: "That deck no longer exists." }, 404);
    }

    const { data: cards, error: cardLookup } = await asService
      .from("cards")
      .select("word, position")
      .eq("deck_id", intoDeck);

    if (cardLookup) {
      return reply({ error: `Could not read that deck: ${cardLookup.message}` }, 500);
    }

    existingWords = (cards ?? []).map((c) => String(c.word));
    existingDeckName = String(deck.name ?? "");
    nextPosition = (cards ?? []).reduce(
      (high, c) => Math.max(high, Number(c.position ?? 0) + 1),
      0,
    );

    // The database enforces 100 per deck with a trigger, but it does so one
    // row at a time, part way through the insert. Catching it here means the
    // player is told before a model call is paid for, not after.
    const room = MAX_WORDS - existingWords.length;
    if (room <= 0) {
      return reply({
        error: `That deck is full. A deck holds ${MAX_WORDS} words.`,
      }, 409);
    }
    if (count > room) {
      return reply({
        error: room === 1
          ? "There is room for 1 more word in that deck."
          : `There is room for ${room} more words in that deck.`,
      }, 409);
    }
  }

  // Everything below happens before a single token is spent.
  const since = new Date(Date.now() - 24 * 60 * 60 * 1000).toISOString();

  // 1 and 2: this player's share.
  const { data: mine, error: mineError } = await asService
    .from("generations")
    .select("total_tokens")
    .eq("owner_id", ownerId)
    .gt("created_at", since);

  if (mineError) return reply({ error: "Could not check your quota." }, 500);

  const runsUsed = mine?.length ?? 0;
  const tokensUsed = (mine ?? []).reduce(
    (sum, row) => sum + Number(row.total_tokens ?? 0),
    0,
  );

  const { data: limitRow } = await asService.rpc("generations_token_limit");
  const tokenLimit = Number(limitRow ?? USER_DAILY_TOKENS);

  if (tokensUsed >= tokenLimit) {
    return reply({
      error: "You have used your generator budget for today. It refills over the next day.",
      tokens_used: tokensUsed,
      tokens_limit: tokenLimit,
    }, 429);
  }

  if (runsUsed >= USER_DAILY_RUNS) {
    return reply({
      error: `You have made ${USER_DAILY_RUNS} decks today. Try again tomorrow.`,
      runs_used: runsUsed,
      runs_limit: USER_DAILY_RUNS,
    }, 429);
  }

  // 3: the whole project. Google's limits are per project, so one player
  // behaving perfectly is no guarantee there is anything left.
  const { count: projectRuns } = await asService
    .from("generations")
    .select("id", { count: "exact", head: true })
    .gt("created_at", since);

  if ((projectRuns ?? 0) >= PROJECT_DAILY_RUNS) {
    return reply({
      error: "The generator is busy today and has stopped taking requests. Try again tomorrow.",
    }, 503);
  }

  // Deck limit, so nobody spends a generation on a deck that cannot be saved.
  const { count: deckCount } = await asService
    .from("decks")
    .select("id", { count: "exact", head: true })
    .eq("owner_id", ownerId);

  if (!intoDeck && (deckCount ?? 0) >= 50) {
    return reply({ error: "You have 50 decks. Delete one before making another." }, 409);
  }

  // The generation itself counts whether or not it works, so that a request
  // engineered to fail cannot be used to spend tokens for free.
  // A failed generation still counts, and still records what it cost. A
  // request engineered to fail would otherwise be free tokens.
  const spent: Usage = { input: 0, output: 0, total: 0 };
  const logGeneration = (succeeded: boolean) =>
    asService.from("generations").insert({
      owner_id: ownerId,
      topic,
      word_count: count,
      succeeded,
      input_tokens: spent.input,
      output_tokens: spent.output,
      total_tokens: spent.total,
    });

  const charge = (usage: Usage) => {
    spent.input += usage.input;
    spent.output += usage.output;
    spent.total += usage.total;
  };

  let cards: Card[] = [];
  let deckName = topic.slice(0, 60);
  let changes: unknown[] = [];
  let examined = 0;

  try {
    // Step 1: build.
    const models = modelOverride ? [modelOverride] : MODELS;
    const thinking = thinkingOverride || "low";
    const first = await askWithRetry(
      geminiKey,
      buildPrompt(topic, count, existingWords, existingDeckName),
      BUILD_SCHEMA,
      models,
      thinking,
    );
    charge(first.usage);
    const built = first.data;
    if (built.usable === false) {
      await logGeneration(false);
      return reply({ error: String(built.reason ?? "That topic is too broad.") }, 422);
    }

    cards = (built.deck as Card[]) ?? [];
    const named = String(built.name ?? "").trim();
    if (named) deckName = named.slice(0, 60);
    if (cards.length === 0) throw new Error("the model returned no words");

    // Step 2: repair. A failure here is survivable, because an unrepaired
    // deck still plays. Losing the whole generation over it would not be.
    try {
      const second = await askWithRetry(geminiKey, repairPrompt(cards), REPAIR_SCHEMA, models, thinking);
      charge(second.usage);
      const fixed = (second.data.deck as Card[]) ?? [];
      if (fixed.length === cards.length) {
        cards = fixed;
        changes = (second.data.changes as unknown[]) ?? [];
        examined = Number(second.data.examined ?? 0);
      }
    } catch (_) {
      // Keep the unrepaired deck. A rougher deck beats losing the generation.
    }
  } catch (error) {
    await logGeneration(false);
    if (error instanceof ModelBusy) {
      return reply({
        error: "The generator is busy right now. Give it a minute and try again.",
      }, 503);
    }
    if (error instanceof RateLimited) {
      // Google's own limit, not ours. Worth saying so, because waiting is the
      // only thing that helps and the player has done nothing wrong.
      return reply({
        error: "The generator has hit its daily limit with Google. Try again tomorrow.",
      }, 503);
    }
    return reply({ error: `The generator failed: ${error.message}` }, 502);
  }

  // Clean up before writing. Drop anything the database would reject anyway,
  // and anything repeated, since a duplicate word breaks the unique index and
  // would take the whole insert down with it.
  const banned = bannedHints(topic);
  // Seeded with what the deck already holds. The unique index would reject a
  // repeat anyway, but it would reject the whole insert with it, losing the
  // good words too. Dropping the repeat here keeps the rest.
  const seen = new Set<string>(existingWords.map((w) => w.toLowerCase()));
  const rows = cards
    .map((card) => ({
      word: String(card?.word ?? "").trim(),
      hints: usableHints(card?.hints, banned, String(card?.word ?? "")),
    }))
    .filter((card) => {
      if (!card.word || card.hints.length === 0) return false;
      const key = card.word.toLowerCase();
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    });

  if (rows.length === 0) {
    await logGeneration(false);
    return reply({
      error: intoDeck
        ? "Nothing new came back. Everything it wrote was already in the deck."
        : "Nothing usable came back. Try a different topic.",
    }, 502);
  }

  // Write the deck, then its cards. An existing deck skips the first half.
  const deckId = intoDeck || crypto.randomUUID();
  if (!intoDeck) {
    const { error: deckError } = await asService.from("decks").insert({
      id: deckId,
      owner_id: ownerId,
      name: deckName,
      symbol: "✨",
      topic,
    });
    if (deckError) {
      await logGeneration(false);
      return reply({ error: `Could not save the deck: ${deckError.message}` }, 500);
    }
  } else {
    deckName = existingDeckName;
  }

  const { error: cardsError } = await asService.from("cards").insert(
    rows.map((card, index) => ({
      deck_id: deckId,
      word: card.word,
      hints: card.hints,
      position: nextPosition + index,
    })),
  );

  if (cardsError) {
    // Only clean up a deck this request created. Deleting one the player
    // already had, because an insert into it failed, would destroy work that
    // had nothing to do with this call.
    if (!intoDeck) await asService.from("decks").delete().eq("id", deckId);
    await logGeneration(false);
    return reply({ error: `Could not save the words: ${cardsError.message}` }, 500);
  }

  await logGeneration(true);

  return reply({
    deck_id: deckId,
    name: deckName,
    words: rows.length,
    added_to_existing: Boolean(intoDeck),
    deck_total: existingWords.length + rows.length,
    asked_for: count,
    repaired: changes.length,
    examined,
    dropped,
    model_used: modelOverride || MODELS[0],
    thinking_used: thinkingOverride || "low",
    changes,
    tokens: spent,
    tokens_used: tokensUsed + spent.total,
    tokens_limit: tokenLimit,
    runs_used: runsUsed + 1,
    runs_limit: USER_DAILY_RUNS,
  });
});
