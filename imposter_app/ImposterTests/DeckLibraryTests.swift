import XCTest
@testable import Imposter

/// The parts of the deck library that do not need a network.
///
/// The fetching itself is not covered here. There is no seam to put a fake
/// client behind, and building one would be more machinery than it is worth
/// while the API contract is already checked directly against Postgres.
final class DeckLibraryTests: XCTestCase {

    // MARK: - The hint rule
    //
    // This mirrors valid_hints() in the database. Two copies of one rule can
    // drift apart, so these are the same cases that were probed against
    // Postgres. If one side changes, this should fail.

    private func hints(_ values: [String]) -> String? {
        DeckLibrary.problemWithHints(values)
    }

    func testFiveRealHintsAreAccepted() {
        XCTAssertNil(hints(["cheese", "oven", "slice", "italy", "delivery"]))
    }

    func testHintsMayContainSpacesInsideThem() {
        XCTAssertNil(hints(["deep dish", "wood oven", "new york", "by the slice", "late night"]))
    }

    func testTooFewHintsAreRefused() {
        XCTAssertNotNil(hints(["a", "b", "c", "d"]))
        XCTAssertNotNil(hints([]))
    }

    func testTooManyHintsAreRefused() {
        XCTAssertNotNil(hints(["a", "b", "c", "d", "e", "f"]))
    }

    func testAnEmptyHintIsRefused() {
        XCTAssertNotNil(hints(["a", "", "c", "d", "e"]))
    }

    /// The database let a tab through once, because btrim only strips spaces.
    /// These are the cases that caught it.
    func testWhitespaceOnlyHintsAreRefused() {
        XCTAssertNotNil(hints(["a", "b", "   ", "d", "e"]), "spaces")
        XCTAssertNotNil(hints(["a", "b", "\t", "d", "e"]), "tab")
        XCTAssertNotNil(hints(["a", "b", "\n", "d", "e"]), "newline")
        XCTAssertNotNil(hints(["a", "b", " \t \n ", "d", "e"]), "mixed")
    }

    func testTheComplaintSaysHowManyHintsThereAre() {
        XCTAssertEqual(hints(["a", "b"]), "A card needs exactly 5 hints. This one has 2.")
    }

    func testTheComplaintCountsBlanks() {
        XCTAssertEqual(hints(["a", "", "c", "d", "e"]), "One hint is empty.")
        XCTAssertEqual(hints(["", "", "c", "d", "e"]), "2 hints are empty.")
    }

    /// Every built in card has to satisfy the same rule the server enforces,
    /// otherwise a deck that ships could not be saved back.
    func testEveryBuiltInCardWouldBeAcceptedByTheServer() {
        for deck in Decks.all {
            for card in deck.cards {
                XCTAssertNil(
                    DeckLibrary.problemWithHints(card.hints),
                    "\(deck.name): \(card.word)"
                )
            }
        }
    }

    // MARK: - The limit

    func testAFreshLibraryIsNotAtTheLimit() {
        let library = DeckLibrary()
        XCTAssertFalse(library.isAtLimit)
        XCTAssertEqual(library.remainingSlots, DeckLibrary.deckLimit)
    }

    func testTheLimitMatchesTheDatabaseTrigger() {
        XCTAssertEqual(DeckLibrary.deckLimit, 50)
    }

    func testBuiltInDecksAreAlwaysOffered() {
        let library = DeckLibrary()
        XCTAssertEqual(library.all.map(\.id), Decks.all.map(\.id))
        XCTAssertTrue(library.custom.isEmpty)
    }
}

// MARK: - The deck list the game draws from

/// `setAvailableDecks` decides what happens to a player's selection when the
/// custom decks finish loading, or when one is made or deleted.
final class AvailableDecksTests: XCTestCase {

    private func deck(_ id: String, cards: Int = 1) -> Deck {
        Deck(
            id: id,
            name: id.capitalized,
            symbol: "🃏",
            cards: (0..<cards).map {
                Card(word: "\(id)-\($0)", hints: ["a", "b", "c", "d", "e"])
            }
        )
    }

    func testStartsWithOnlyTheBuiltInDecks() {
        let settings = GameSettings()
        XCTAssertEqual(settings.availableDecks.map(\.id), Decks.all.map(\.id))
        XCTAssertEqual(settings.selectedDecks.count, Decks.all.count)
    }

    /// A deck someone just made should be in play without them going to tick
    /// it, so anything new arrives selected.
    func testNewDecksArriveSelected() {
        let settings = GameSettings()
        settings.setAvailableDecks(Decks.all + [deck("custom-1")])

        XCTAssertTrue(settings.selectedDecks.contains { $0.id == "custom-1" })
        XCTAssertEqual(settings.selectedDecks.count, Decks.all.count + 1)
    }

    func testADeckThatGoesAwayLeavesTheSelection() {
        let settings = GameSettings()
        settings.setAvailableDecks(Decks.all + [deck("custom-1")])
        settings.setAvailableDecks(Decks.all)

        XCTAssertFalse(settings.selectedDeckIDs.contains("custom-1"),
                       "a dead id must not linger in the selection")
        XCTAssertEqual(settings.selectedDecks.count, Decks.all.count)
    }

    func testDeselectingSurvivesARefreshThatChangesNothing() {
        let settings = GameSettings()
        let custom = deck("custom-1")
        settings.setAvailableDecks(Decks.all + [custom])
        settings.toggle(custom)
        XCTAssertFalse(settings.isSelected(custom))

        settings.setAvailableDecks(Decks.all + [custom])
        XCTAssertFalse(settings.isSelected(custom),
                       "a refresh must not quietly turn a deck back on")
    }

    func testSelectAllCoversCustomDecksToo() {
        let settings = GameSettings()
        settings.setAvailableDecks(Decks.all + [deck("custom-1"), deck("custom-2")])
        settings.deselectAllDecks()
        settings.selectAllDecks()

        XCTAssertEqual(settings.selectedDecks.count, Decks.all.count + 2)
        XCTAssertTrue(settings.canStart)
    }

    func testSummaryCountsCustomDecks() {
        let settings = GameSettings()
        settings.setAvailableDecks(Decks.all + [deck("custom-1")])
        XCTAssertEqual(settings.deckSummary, "All 4 decks")

        settings.toggle(deck("custom-1"))
        XCTAssertEqual(settings.deckSummary, "3 of 4 decks")
    }

    func testRandomDeckCanReturnACustomOne() {
        let settings = GameSettings()
        let custom = deck("custom-only")
        settings.setAvailableDecks([custom])

        for _ in 0..<50 {
            XCTAssertEqual(settings.randomDeck().id, "custom-only")
        }
    }

    func testDeselectingEverythingStopsTheGameStarting() {
        let settings = GameSettings()
        settings.setAvailableDecks(Decks.all + [deck("custom-1")])
        settings.deselectAllDecks()

        XCTAssertFalse(settings.canStart)
        XCTAssertEqual(settings.deckSummary, "None selected")
    }

    /// Losing the network must not silently empty the word pool mid session.
    func testCustomDecksDisappearingLeavesTheBuiltInOnesPlayable() {
        let settings = GameSettings()
        settings.setAvailableDecks(Decks.all + [deck("custom-1")])
        settings.setAvailableDecks(Decks.all)

        XCTAssertTrue(settings.canStart)
        XCTAssertGreaterThan(settings.selectedCardCount, 0)
    }

    func testSelectedCardCountAddsUpAcrossBuiltInAndCustom() {
        let settings = GameSettings()
        let custom = deck("custom-1", cards: 7)
        settings.setAvailableDecks(Decks.all + [custom])

        let builtInTotal = Decks.all.reduce(0) { $0 + $1.cards.count }
        XCTAssertEqual(settings.selectedCardCount, builtInTotal + 7)
    }
}
