import XCTest
@testable import Imposter

/// The storage model and its conversion down to what the game plays with.
///
/// This is the seam between the database and the game. A mistake here is quiet:
/// the app keeps working, it just shows the wrong words in the wrong order, or
/// refetches everything on every launch because a date failed to decode.
final class StoredDeckTests: XCTestCase {

    private func card(_ word: String, _ position: Int) -> StoredCard {
        StoredCard(word: word, hints: ["a", "b", "c", "d", "e"], position: position)
    }

    // MARK: - Conversion to the game model

    func testAsDeckSortsCardsByPosition() {
        let deck = StoredDeck(
            name: "Jumbled",
            cards: [card("third", 2), card("first", 0), card("second", 1)]
        )
        XCTAssertEqual(deck.asDeck.cards.map(\.word), ["first", "second", "third"])
    }

    func testAsDeckUsesTheUUIDStringAsItsID() {
        let id = UUID()
        let deck = StoredDeck(id: id, name: "Mine", cards: [card("x", 0)])
        XCTAssertEqual(deck.asDeck.id, id.uuidString)
    }

    /// Custom deck ids must never collide with the built in ones, because the
    /// deck picker keeps both in a single set of selected ids.
    func testCustomDeckIDsCannotCollideWithBuiltInOnes() {
        let builtIn = Set(Decks.all.map(\.id))
        for _ in 0..<200 {
            let deck = StoredDeck(name: "Mine", cards: [])
            XCTAssertFalse(builtIn.contains(deck.asDeck.id))
        }
    }

    func testAsDeckCarriesNameAndSymbol() {
        let deck = StoredDeck(name: "Snacks", symbol: "🍿", cards: [card("popcorn", 0)])
        XCTAssertEqual(deck.asDeck.name, "Snacks")
        XCTAssertEqual(deck.asDeck.symbol, "🍿")
    }

    func testAsDeckDropsPositionsAndIDsTheGameHasNoUseFor() {
        let deck = StoredDeck(name: "Any", cards: [card("word", 7)])
        XCTAssertEqual(deck.asDeck.cards, [Card(word: "word", hints: ["a", "b", "c", "d", "e"])])
    }

    func testEmptyDeckConvertsToAnEmptyDeckRatherThanFailing() {
        XCTAssertTrue(StoredDeck(name: "Empty", cards: []).asDeck.cards.isEmpty)
    }

    // MARK: - Decoding what the server sends

    /// StoredDeck has no date strategy of its own, it takes whatever the
    /// decoder is configured with. The cache uses .iso8601, so these do too.
    private func decode(_ json: String) throws -> StoredDeck {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(StoredDeck.self, from: Data(json.utf8))
    }

    /// The deck list query leaves cards out on purpose. If that failed to
    /// decode, the whole sync would fall over.
    func testDecodesASummaryRowWithNoCards() throws {
        let deck = try decode("""
        {"id":"11111111-1111-1111-1111-111111111111","name":"Summary",
         "symbol":"🧪","topic":null,"updated_at":"2026-11-19T21:02:06Z"}
        """)
        XCTAssertEqual(deck.name, "Summary")
        XCTAssertTrue(deck.cards.isEmpty)
        XCTAssertNil(deck.topic)
    }

    func testDecodesTheSnakeCaseUpdatedAtKey() throws {
        let deck = try decode("""
        {"id":"11111111-1111-1111-1111-111111111111","name":"Dated",
         "symbol":"🧪","updated_at":"2026-11-19T21:02:06Z"}
        """)
        let expected = ISO8601DateFormatter().date(from: "2026-11-19T21:02:06Z")
        XCTAssertEqual(deck.updatedAt, try XCTUnwrap(expected))
    }

    func testAMissingUpdatedAtIsAnError() {
        XCTAssertThrowsError(try decode("""
        {"id":"11111111-1111-1111-1111-111111111111","name":"No date","symbol":"🧪"}
        """), "updated_at drives the whole sync, so it cannot be optional")
    }

    func testRoundTripsThroughJSON() throws {
        let original = StoredDeck(
            name: "Trip",
            symbol: "🛰",
            topic: "space",
            cards: [card("one", 0), card("two", 1)]
        )
        let data = try JSONEncoder().encode(original)
        let back = try JSONDecoder().decode(StoredDeck.self, from: data)

        XCTAssertEqual(back.id, original.id)
        XCTAssertEqual(back.name, original.name)
        XCTAssertEqual(back.topic, original.topic)
        XCTAssertEqual(back.cards.map(\.word), ["one", "two"])
        XCTAssertEqual(back.cards.map(\.id), original.cards.map(\.id))
    }

    /// Ids come from the phone so an edit made offline can name the row it
    /// will change. Two decks must never be handed the same one.
    func testGeneratedIDsAreUnique() {
        let ids = (0..<500).map { _ in StoredDeck(name: "x", cards: []).id }
        XCTAssertEqual(Set(ids).count, 500)
    }
}
