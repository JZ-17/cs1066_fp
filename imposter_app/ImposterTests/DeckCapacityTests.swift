import XCTest
@testable import Imposter

/// How much room is left in a deck.
///
/// This decides what the generator is allowed to ask for. Get it wrong and
/// the player picks a number, waits through a model call, and is told no by
/// a database trigger afterwards. The point of knowing it here is that the
/// slider stops at the right place and the refusal never happens.
@MainActor
final class DeckCapacityTests: XCTestCase {

    private let library = DeckLibrary()

    private func deck(_ wordCount: Int) -> StoredDeck {
        StoredDeck(
            name: "Test",
            symbol: "🃏",
            topic: nil,
            cards: (0..<wordCount).map {
                StoredCard(word: "word\($0)", hints: ["a"], position: $0)
            }
        )
    }

    func testAnEmptyDeckHasRoomForTheWholeLimit() {
        XCTAssertEqual(library.roomLeft(in: deck(0)), DeckLibrary.cardLimit)
    }

    func testAPartlyFullDeckHasRoomForTheRest() {
        // The case from the brief: a deck of 5 can take 95 more.
        XCTAssertEqual(library.roomLeft(in: deck(5)), 95)
        XCTAssertEqual(library.roomLeft(in: deck(60)), 40)
        XCTAssertEqual(library.roomLeft(in: deck(99)), 1)
    }

    func testAFullDeckHasNoRoom() {
        XCTAssertEqual(library.roomLeft(in: deck(100)), 0)
    }

    func testRoomNeverGoesNegative() {
        // A deck should never hold more than the limit, but if one ever did,
        // a negative here would become a slider range that crashes.
        XCTAssertEqual(library.roomLeft(in: deck(140)), 0)
    }

    func testTheLimitMatchesTheServer() {
        // MAX_WORDS in the edge function and the card_limit trigger both say
        // 100. Three copies of one number, and this is the one the slider
        // reads.
        XCTAssertEqual(DeckLibrary.cardLimit, 100)
    }
}
