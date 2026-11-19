import XCTest
@testable import Imposter

/// The on disk copy that makes custom decks playable with no signal.
///
/// Most of these are about failing quietly. A cache that is missing, truncated
/// or left over from an older build is a normal thing to find on a phone, and
/// none of it is worth an error in front of a player. It just means falling
/// back to the three decks compiled into the app.
final class DeckCacheTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("DeckCacheTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeCache() -> DeckCache { DeckCache(folder: folder) }

    private var sample: [StoredDeck] {
        [
            StoredDeck(name: "Snacks", symbol: "🍿", topic: "food", cards: [
                StoredCard(word: "popcorn", hints: ["movie", "butter", "kernel", "bag", "salt"], position: 0),
                StoredCard(word: "pretzel", hints: ["twist", "salt", "soft", "mustard", "mall"], position: 1),
            ]),
            StoredDeck(name: "Tools", symbol: "🔧", cards: []),
        ]
    }

    // MARK: - The normal path

    func testLoadsNothingBeforeAnythingIsSaved() {
        XCTAssertTrue(makeCache().load().isEmpty)
    }

    func testSavesAndLoadsBack() {
        let cache = makeCache()
        cache.save(sample)

        let loaded = cache.load()
        XCTAssertEqual(loaded.count, 2)
        XCTAssertEqual(loaded.map(\.name), ["Snacks", "Tools"])
        XCTAssertEqual(loaded[0].cards.map(\.word), ["popcorn", "pretzel"])
        XCTAssertEqual(loaded[0].cards[0].hints.count, 5)
    }

    func testKeepsTheIDsThatOfflineEditsDependOn() {
        let cache = makeCache()
        // Captured once: `sample` is computed, so reading it twice would mint
        // fresh UUIDs and the comparison could never pass.
        let decks = sample
        cache.save(decks)

        let loaded = cache.load()
        XCTAssertEqual(loaded.map(\.id), decks.map(\.id))
        XCTAssertEqual(loaded[0].cards.map(\.id), decks[0].cards.map(\.id))
    }

    func testSavingAgainReplacesRatherThanAppends() {
        let cache = makeCache()
        cache.save(sample)
        cache.save([StoredDeck(name: "Only one", cards: [])])

        XCTAssertEqual(cache.load().map(\.name), ["Only one"])
    }

    func testSavingAnEmptyListClearsTheDecks() {
        let cache = makeCache()
        cache.save(sample)
        cache.save([])
        XCTAssertTrue(cache.load().isEmpty)
    }

    func testRecordsWhenItWasSaved() {
        let cache = makeCache()
        XCTAssertNil(cache.savedAt())

        let before = Date()
        cache.save(sample)
        let saved = try? XCTUnwrap(cache.savedAt())

        XCTAssertNotNil(saved)
        XCTAssertGreaterThanOrEqual(saved!.timeIntervalSince1970, before.timeIntervalSince1970 - 1)
    }

    func testClearRemovesEverything() {
        let cache = makeCache()
        cache.save(sample)
        cache.clear()

        XCTAssertTrue(cache.load().isEmpty)
        XCTAssertNil(cache.savedAt())
    }

    func testClearingWhenThereIsNothingThereIsHarmless() {
        makeCache().clear()
        XCTAssertTrue(makeCache().load().isEmpty)
    }

    // MARK: - Things that go wrong

    func testGarbageOnDiskLoadsAsEmptyRatherThanThrowing() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json at all".utf8)
            .write(to: folder.appendingPathComponent("custom-decks.json"))

        XCTAssertTrue(makeCache().load().isEmpty)
    }

    func testATruncatedFileLoadsAsEmpty() throws {
        let cache = makeCache()
        cache.save(sample)

        let file = folder.appendingPathComponent("custom-decks.json")
        let whole = try Data(contentsOf: file)
        try whole.prefix(whole.count / 2).write(to: file)

        XCTAssertTrue(makeCache().load().isEmpty)
    }

    /// A cache written by an older build must be ignored, not decoded into
    /// something the current app would misread.
    func testACacheFromAnotherVersionIsIgnored() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = """
        {"version":999,"savedAt":"2026-01-01T00:00:00Z","decks":[]}
        """
        try Data(stale.utf8).write(to: folder.appendingPathComponent("custom-decks.json"))

        XCTAssertTrue(makeCache().load().isEmpty)
    }

    func testSurvivesABigDeckAtTheRealLimit() {
        let cards = (0..<100).map {
            StoredCard(word: "word\($0)", hints: ["a", "b", "c", "d", "e"], position: $0)
        }
        let decks = (0..<DeckLibrary.deckLimit).map {
            StoredDeck(name: "Deck \($0)", cards: cards)
        }

        let cache = makeCache()
        cache.save(decks)

        let loaded = cache.load()
        XCTAssertEqual(loaded.count, DeckLibrary.deckLimit)
        XCTAssertEqual(loaded.last?.cards.count, 100)
    }
}
