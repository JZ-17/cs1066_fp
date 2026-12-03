import Foundation
import Observation
import Supabase

/// Every deck the game can draw from: the three built in ones, plus whatever
/// this player has made.
///
/// Read offline, write online for creation. Creating a deck needs the network
/// anyway, because the words come from a model. Renames, deletes and card
/// edits can be queued and replayed, which is safe here because an anonymous
/// account only ever lives on one phone, so no two devices can edit the same
/// row and there is nothing to reconcile.
@Observable
final class DeckLibrary {

    enum Status: Equatable {
        case idle
        case loading
        /// Fetched from the server just now.
        case live
        /// Showing the cache because the server could not be reached.
        case offline
        /// Reached the server and it said no.
        case failed(String)
    }

    /// Matches the trigger in the migration. Shown in the UI before a player
    /// spends a generation they will not be allowed to save.
    static let deckLimit = 50

    private(set) var stored: [StoredDeck] = []
    private(set) var status: Status = .idle
    private(set) var lastUpdated: Date?

    /// What the deck picker lists and what a round draws from.
    var custom: [Deck] { stored.map(\.asDeck) }
    var all: [Deck] { Decks.all + custom }

    var isAtLimit: Bool { stored.count >= Self.deckLimit }
    var remainingSlots: Int { max(0, Self.deckLimit - stored.count) }

    private let cache = DeckCache()
    private let client: SupabaseClient?

    init() {
        // Shared, so the decks and the account are never looking at two
        // different sessions.
        client = Supa.client
    }

    // MARK: Loading

    /// Call once at launch.
    ///
    /// The cache is read first, so the deck picker has something to draw
    /// immediately instead of a spinner. The refresh then tops it up.
    @MainActor
    func start() async {
        stored = cache.load()
        lastUpdated = cache.savedAt()
        if !stored.isEmpty { status = .offline }
        await refresh()
    }

    /// Pulls down only what changed.
    ///
    /// Two queries at most, and on a launch where nothing has changed it is one
    /// small one. Asking for every deck with every card would mean a few
    /// thousand rows on every launch to learn that nothing happened.
    ///
    ///  1. the deck list, without cards. Fifty short rows.
    ///  2. the cards of only those decks whose updated_at moved, in one `in`
    ///     query rather than one request per deck.
    ///
    /// Decks missing from step 1 were deleted elsewhere, so they are dropped.
    /// That is why no tombstone table is needed.
    @MainActor
    func refresh() async {
        guard let client else {
            // No key set yet. The three built in decks still work.
            status = .idle
            return
        }

        status = .loading
        do {
            try await signInIfNeeded(client)

            let summaries: [StoredDeck] = try await Net.retrying {
                try await client
                    .from("decks")
                    .select("id,name,symbol,topic,updated_at")
                    .order("updated_at", ascending: false)
                    .execute()
                    .value
            }

            let cached = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })

            // A deck needs its cards if we have never had them, or if the
            // server says it moved since we last looked.
            let staleIDs = summaries
                .filter { summary in
                    guard let known = cached[summary.id], !known.cards.isEmpty else { return true }
                    return summary.updatedAt > known.updatedAt
                }
                .map(\.id)

            var cardsByDeck: [UUID: [StoredCard]] = [:]
            if !staleIDs.isEmpty {
                let rows: [CardRow] = try await Net.retrying {
                    try await client
                        .from("cards")
                        .select("id,deck_id,word,hints,position")
                        .in("deck_id", values: staleIDs.map(\.uuidString))
                        .execute()
                        .value
                }
                cardsByDeck = Dictionary(grouping: rows, by: \.deckID)
                    .mapValues { $0.map(\.asStoredCard) }
            }

            stored = summaries.map { summary in
                var deck = summary
                deck.cards = cardsByDeck[summary.id] ?? cached[summary.id]?.cards ?? []
                return deck
            }

            cache.save(stored)
            lastUpdated = Date()
            status = .live
        } catch {
            // Keep whatever the cache gave us. A failed refresh must never
            // empty a list the player is looking at.
            status = stored.isEmpty ? .failed(Self.describe(error)) : .offline
        }
    }

    // MARK: Writing
    //
    // Online only for now. Each edit changes the local copy first so the
    // screen reacts at once, then sends it. If the send fails the local copy
    // is put back, because showing a rename that did not happen is worse than
    // showing an error.

    enum WriteError: LocalizedError {
        case offline
        case badHints(String)
        case server(String)

        var errorDescription: String? {
            switch self {
            case .offline:            "You need a connection for this."
            case .badHints(let why):  why
            case .server(let why):    why
            }
        }
    }

    @MainActor
    func rename(deckID: UUID, to newName: String) async throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 60 else {
            throw WriteError.badHints("A deck name has to be 1 to 60 characters.")
        }
        guard let client else { throw WriteError.offline }
        guard let index = stored.firstIndex(where: { $0.id == deckID }) else { return }

        let previous = stored[index]
        stored[index].name = trimmed

        do {
            try await client.from("decks")
                .update(["name": trimmed])
                .eq("id", value: deckID.uuidString)
                .execute()
            cache.save(stored)
        } catch {
            stored[index] = previous
            throw WriteError.server(Self.describe(error))
        }
    }

    @MainActor
    func deleteDeck(_ deckID: UUID) async throws {
        guard let client else { throw WriteError.offline }
        guard let index = stored.firstIndex(where: { $0.id == deckID }) else { return }

        let previous = stored
        stored.remove(at: index)

        do {
            // The cards go too, by the cascade on the foreign key.
            try await client.from("decks")
                .delete()
                .eq("id", value: deckID.uuidString)
                .execute()
            cache.save(stored)
        } catch {
            stored = previous
            throw WriteError.server(Self.describe(error))
        }
    }

    @MainActor
    func updateCard(_ card: StoredCard, in deckID: UUID) async throws {
        if let complaint = Self.problemWithHints(card.hints) {
            throw WriteError.badHints(complaint)
        }
        let word = card.word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty else { throw WriteError.badHints("A card needs a word.") }

        guard let client else { throw WriteError.offline }
        guard let deckIndex = stored.firstIndex(where: { $0.id == deckID }),
              let cardIndex = stored[deckIndex].cards.firstIndex(where: { $0.id == card.id })
        else { return }

        let previous = stored[deckIndex].cards[cardIndex]
        var edited = card
        edited.word = word
        edited.hints = Self.usableHints(card.hints)
        stored[deckIndex].cards[cardIndex] = edited

        do {
            try await client.from("cards")
                .update(CardPatch(word: edited.word, hints: edited.hints))
                .eq("id", value: card.id.uuidString)
                .execute()
            cache.save(stored)
        } catch {
            stored[deckIndex].cards[cardIndex] = previous
            throw WriteError.server(Self.describe(error))
        }
    }

    @MainActor
    func deleteCard(_ cardID: UUID, from deckID: UUID) async throws {
        guard let client else { throw WriteError.offline }
        guard let deckIndex = stored.firstIndex(where: { $0.id == deckID }) else { return }

        let previous = stored[deckIndex].cards
        stored[deckIndex].cards.removeAll { $0.id == cardID }

        do {
            try await client.from("cards")
                .delete()
                .eq("id", value: cardID.uuidString)
                .execute()
            cache.save(stored)
        } catch {
            stored[deckIndex].cards = previous
            throw WriteError.server(Self.describe(error))
        }
    }

    /// Makes an empty deck. Words are added to it afterwards.
    ///
    /// The id is made here rather than by Postgres so the caller can navigate
    /// straight to the new deck without waiting to be told its name.
    @MainActor
    @discardableResult
    func createDeck(name: String, symbol: String, topic: String? = nil) async throws -> UUID {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 60 else {
            throw WriteError.badHints("A deck name has to be 1 to 60 characters.")
        }
        guard !isAtLimit else {
            throw WriteError.badHints(
                "You have \(Self.deckLimit) decks. Delete one before making another."
            )
        }
        guard let client else { throw WriteError.offline }

        let session: Session
        do {
            try await signInIfNeeded(client)
            session = try await client.auth.session
        } catch {
            throw WriteError.server(Self.describe(error))
        }

        let deck = StoredDeck(name: trimmed, symbol: symbol, topic: topic, cards: [])
        struct DeckInsert: Encodable {
            let id: UUID
            let owner_id: UUID
            let name: String
            let symbol: String
            let topic: String?
        }

        do {
            try await client.from("decks").insert(
                DeckInsert(
                    id: deck.id,
                    owner_id: session.user.id,
                    name: trimmed,
                    symbol: symbol,
                    topic: topic
                )
            ).execute()
        } catch {
            throw WriteError.server(Self.describe(error))
        }

        stored.insert(deck, at: 0)
        cache.save(stored)
        return deck.id
    }

    /// How much of today's generator allowance is left.
    ///
    /// Read from the database rather than counted locally, because the
    /// allowance belongs to the account and the same account can be on
    /// another phone. A stale local count would promise a deck the server
    /// then refuses.
    private(set) var tokensUsedToday: Int?
    private(set) var tokenLimit: Int?

    /// 0 to 1, for a bar. Nil until the first read comes back.
    var allowanceLeft: Double? {
        guard let used = tokensUsedToday, let limit = tokenLimit, limit > 0 else { return nil }
        return max(0, min(1, 1 - Double(used) / Double(limit)))
    }

    var hasAllowance: Bool { (allowanceLeft ?? 1) > 0 }

    @MainActor
    func refreshQuota() async {
        guard let client else { return }
        // Both of these read auth.uid(), so there has to be a session first.
        // Without this the allowance never resolves on a screen opened before
        // the library has loaded.
        guard (try? await signInIfNeeded(client)) != nil else { return }

        tokensUsedToday = try? await client.rpc("generations_tokens_used").execute().value as Int
        tokenLimit = try? await client.rpc("generations_token_limit").execute().value as Int
    }

    /// Asks the server to write a deck from a topic.
    ///
    /// The model call happens in an Edge Function, not here, so the Gemini key
    /// never ships inside the app. The function also enforces the daily budget,
    /// which a check in Swift could not: the same publishable key this app
    /// uses can be pointed at that endpoint by hand.
    ///
    /// Returns the new deck's id once it is saved and the list has caught up.
    @MainActor
    /// The most words the generator will add to a deck that already exists.
    static let cardLimit = 100

    /// How many more words will fit in a deck.
    ///
    /// The database enforces this with a trigger, one row at a time, part way
    /// through the insert. Knowing it here means the slider can stop at the
    /// right number instead of letting someone ask for words that cannot fit.
    func roomLeft(in deck: StoredDeck) -> Int {
        max(0, Self.cardLimit - deck.cards.count)
    }

    /// Adds generated words to a deck the player already has.
    ///
    /// The same endpoint as a new deck, with the deck's id attached. The
    /// server does the work that matters: it checks the deck is theirs, hands
    /// the model the words already in it so nothing repeats, and refuses
    /// before spending anything if there is not room.
    ///
    /// Returns how many words actually landed, which is not always what was
    /// asked for. The filters drop a word that loses all its hints, and
    /// anything the model wrote twice.
    @discardableResult
    func addGeneratedCards(to deckId: UUID, prompt: String, count: Int) async throws -> Int {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WriteError.badHints("Say what to add first.")
        }
        guard let client else { throw WriteError.offline }

        struct Request: Encodable {
            let topic: String
            let count: Int
            let deck_id: String
        }
        struct Reply: Decodable {
            let deck_id: UUID?
            let words: Int?
            let deck_total: Int?
            let error: String?
        }

        let reply: Reply
        do {
            try await signInIfNeeded(client)
            reply = try await client.functions.invoke(
                "generate-deck",
                options: FunctionInvokeOptions(
                    body: Request(
                        topic: trimmed,
                        count: count,
                        deck_id: deckId.uuidString.lowercased()
                    )
                )
            )
        } catch let error as FunctionsError {
            throw WriteError.server(Self.explain(error))
        } catch {
            throw WriteError.server(Self.describe(error))
        }

        if let complaint = reply.error { throw WriteError.server(complaint) }

        // The function wrote straight to the database. refresh() picks the
        // new cards up by itself: adding a card bumps the deck's updated_at,
        // which is exactly the signal the sync uses to decide a deck is stale
        // and refetch its cards.
        await refresh()
        await refreshQuota()
        return reply.words ?? 0
    }

    func generateDeck(prompt: String, count: Int) async throws -> UUID {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WriteError.badHints("Pick a topic first.") }
        guard !isAtLimit else {
            throw WriteError.badHints(
                "You have \(Self.deckLimit) decks. Delete one before making another."
            )
        }
        guard let client else { throw WriteError.offline }

        struct Request: Encodable {
            let topic: String
            let count: Int
        }
        struct Reply: Decodable {
            let deck_id: UUID?
            let words: Int?
            let error: String?
        }

        let reply: Reply
        do {
            try await signInIfNeeded(client)
            reply = try await client.functions.invoke(
                "generate-deck",
                options: FunctionInvokeOptions(
                    body: Request(topic: trimmed, count: count)
                )
            )
        } catch let error as FunctionsError {
            // The function answers a refusal with a real status code, so the
            // body carries the sentence to show rather than a generic failure.
            throw WriteError.server(Self.explain(error))
        } catch {
            throw WriteError.server(Self.describe(error))
        }

        if let complaint = reply.error { throw WriteError.server(complaint) }
        guard let id = reply.deck_id else {
            throw WriteError.server("The generator did not return a deck.")
        }

        // The function wrote straight to the database, so the local list has
        // to be told. Refreshing also picks up the new allowance.
        await refresh()
        await refreshQuota()
        return id
    }

    /// Pulls the message out of a non 2xx reply from the function.
    private static func explain(_ error: FunctionsError) -> String {
        if case .httpError(_, let data) = error,
           let payload = try? JSONDecoder().decode([String: String].self, from: data),
           let message = payload["error"] {
            return message
        }
        return "The generator could not be reached."
    }

    /// Adds a word to a deck. Lands at the end of the running order.
    @MainActor
    func addCard(word: String, hints: [String], to deckID: UUID) async throws {
        if let complaint = Self.problemWithHints(hints) {
            throw WriteError.badHints(complaint)
        }
        let cleanWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWord.isEmpty else { throw WriteError.badHints("A card needs a word.") }

        guard let client else { throw WriteError.offline }
        guard let index = stored.firstIndex(where: { $0.id == deckID }) else { return }

        guard !stored[index].cards.contains(where: {
            $0.word.caseInsensitiveCompare(cleanWord) == .orderedSame
        }) else {
            // The database has a unique constraint on this. Catching it here
            // gives a sentence instead of a 409.
            throw WriteError.badHints("\u{201C}\(cleanWord)\u{201D} is already in this deck.")
        }

        let nextPosition = (stored[index].cards.map(\.position).max() ?? -1) + 1
        let card = StoredCard(
            word: cleanWord,
            hints: Self.usableHints(hints),
            position: nextPosition
        )

        struct CardInsert: Encodable {
            let id: UUID
            let deck_id: UUID
            let word: String
            let hints: [String]
            let position: Int
        }

        do {
            try await client.from("cards").insert(
                CardInsert(
                    id: card.id,
                    deck_id: deckID,
                    word: card.word,
                    hints: card.hints,
                    position: card.position
                )
            ).execute()
        } catch {
            throw WriteError.server(Self.describe(error))
        }

        stored[index].cards.append(card)
        cache.save(stored)
    }

    /// Mirrors the valid_hints check in the database.
    ///
    /// Checking here as well is not duplication for its own sake. The database
    /// is what actually enforces it, but a 400 from Postgres is no use to a
    /// player. This turns the same rule into a sentence they can act on.
    static let maxHints = 5

    /// The hints that actually count.
    ///
    /// A box holding nothing, or a space, or a tab, is not a hint. It is an
    /// empty box. Trimming here means a player can leave the ones they did not
    /// want blank instead of being told off for them.
    static func usableHints(_ hints: [String]) -> [String] {
        hints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Mirrors valid_hints() in the database: one to five, none of them blank.
    static func problemWithHints(_ hints: [String]) -> String? {
        let real = usableHints(hints)
        guard !real.isEmpty else {
            return "A card needs at least one hint."
        }
        guard real.count <= maxHints else {
            return "A card can have at most \(maxHints) hints."
        }
        return nil
    }

    // MARK: Session

    /// Signs in anonymously the first time, then reuses that session.
    ///
    /// The player never sees this. The SDK keeps the session in the keychain,
    /// which tends to outlive the app being deleted, so a reinstall often lands
    /// back on the same account with the same decks.
    private func signInIfNeeded(_ client: SupabaseClient) async throws {
        if (try? await client.auth.session) != nil { return }
        _ = try await client.auth.signInAnonymously()
    }

    private static func describe(_ error: Error) -> String {
        Net.describe(error)
    }
}

/// The columns a card edit writes. A struct rather than a dictionary, because
/// a dictionary holding both a string and an array of strings has no single
/// value type the encoder will accept.
private struct CardPatch: Encodable {
    let word: String
    let hints: [String]
}

// MARK: - Rows as the cards query returns them

/// `cards` rows carry their deck id so one query can cover many decks. The
/// game model has no use for that, so it is dropped on the way in.
private struct CardRow: Decodable {
    let id: UUID
    let deckID: UUID
    let word: String
    let hints: [String]
    let position: Int

    enum CodingKeys: String, CodingKey {
        case id, word, hints, position
        case deckID = "deck_id"
    }

    var asStoredCard: StoredCard {
        StoredCard(id: id, word: word, hints: hints, position: position)
    }
}
