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

    func testOneToFiveRealHintsAreAccepted() {
        XCTAssertNil(hints(["cheese"]))
        XCTAssertNil(hints(["cheese", "oven"]))
        XCTAssertNil(hints(["cheese", "oven", "slice", "italy", "delivery"]))
    }

    func testHintsMayContainSpacesInsideThem() {
        XCTAssertNil(hints(["deep dish", "wood oven", "new york", "by the slice", "late night"]))
    }

    /// Four is a perfectly good card now. None at all is not.
    func testACardNeedsAtLeastOneHint() {
        XCTAssertNil(hints(["a", "b", "c", "d"]))
        XCTAssertNotNil(hints([]))
        XCTAssertNotNil(hints([""]))
        XCTAssertNotNil(hints(["", "  ", "\t"]))
    }

    func testMoreThanFiveAreRefused() {
        XCTAssertNotNil(hints(["a", "b", "c", "d", "e", "f"]))
    }

    /// A blank box is not an error, it is an empty box. It stops counting.
    func testBlankBoxesAreDroppedRatherThanRefused() {
        XCTAssertNil(hints(["a", "", "c", "d", "e"]))
        XCTAssertEqual(DeckLibrary.usableHints(["a", "", "c", "d", "e"]), ["a", "c", "d", "e"])
    }

    func testTabsAndSpacesDoNotCountAsHints() {
        XCTAssertEqual(DeckLibrary.usableHints(["a", "   ", "\t", "\n", "b"]), ["a", "b"])
        XCTAssertEqual(DeckLibrary.usableHints([" padded ", "x"]), ["padded", "x"])
    }

    /// Five real hints plus a blank box is still five, not six.
    func testBlanksDoNotPushACardOverTheLimit() {
        XCTAssertNil(hints(["a", "b", "c", "d", "e", "  "]))
        XCTAssertNotNil(hints(["a", "b", "c", "d", "e", "f"]))
    }

    /// The database let a tab through once, because btrim only strips spaces.
    /// These are the cases that caught it.
    func testACardOfNothingButWhitespaceIsRefused() {
        XCTAssertNotNil(hints(["   "]), "spaces")
        XCTAssertNotNil(hints(["\t"]), "tab")
        XCTAssertNotNil(hints(["\n"]), "newline")
        XCTAssertNotNil(hints([" \t \n "]), "mixed")
    }

    func testTheComplaintsReadAsSentences() {
        XCTAssertEqual(hints([]), "A card needs at least one hint.")
        XCTAssertEqual(hints(["a", "b", "c", "d", "e", "f"]), "A card can have at most 5 hints.")
    }

    func testTheLimitMatchesTheDatabase() {
        XCTAssertEqual(DeckLibrary.maxHints, 5)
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

    /// A deck with no words in it would hand the table the fallback card, so
    /// it must not count towards being able to start.
    func testAnEmptyDeckIsNotPlayable() {
        let settings = GameSettings()
        let empty = Deck(id: "empty", name: "Empty", symbol: "🃏", cards: [])
        settings.setAvailableDecks([empty])

        XCTAssertTrue(settings.selectedDecks.contains { $0.id == "empty" })
        XCTAssertTrue(settings.playableDecks.isEmpty)
        XCTAssertFalse(settings.canStart)
    }

    func testAnEmptyDeckIsNeverDrawnFrom() {
        let settings = GameSettings()
        let empty = Deck(id: "empty", name: "Empty", symbol: "🃏", cards: [])
        settings.setAvailableDecks([empty, deck("has-words", cards: 3)])

        for _ in 0..<100 {
            XCTAssertEqual(settings.randomDeck().id, "has-words")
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
