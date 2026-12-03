import XCTest
@testable import Imposter

/// What a player is told when the network fails.
///
/// These read like cosmetics and are not. A message that sends someone to
/// check a connection that is fine, or to reinstall an app that is fine,
/// costs them the thing they were trying to do. The captive portal case is
/// the one that actually happened: the app refused a sign in page's
/// certificate, which was correct, and then said "could not reach the
/// server", which told nobody anything.
final class NetworkMessageTests: XCTestCase {

    private func message(_ code: URLError.Code) -> String {
        Net.describe(URLError(code))
    }

    // MARK: - A wifi that wants a login

    // A captive portal answers with its own certificate so it can show its
    // page. The app is right to refuse it. Trusting it would mean trusting
    // one from any network, which is the whole attack. So the only safe fix
    // is to say what happened, and these are the shapes that failure takes.

    func testEveryCertificateFailurePointsAtTheWifi() {
        let codes: [URLError.Code] = [
            .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot,
            .serverCertificateHasBadDate,
            .serverCertificateNotYetValid,
            .secureConnectionFailed,
            .appTransportSecurityRequiresSecureConnection,
        ]
        for code in codes {
            XCTAssertTrue(
                message(code).contains("wifi"),
                "\(code) should send the player to the wifi login"
            )
        }
    }

    func testTheWifiMessageSaysWhatToDo() {
        let text = message(.serverCertificateUntrusted)
        XCTAssertTrue(text.contains("Safari"), "should name where to sign in")
        XCTAssertTrue(text.contains("try again"), "should say to come back")
    }

    func testACertificateFailureIsNotCalledAnOutage() {
        // The old message. It reads as "the app is broken" and costs the
        // player the one action that would have worked.
        XCTAssertNotEqual(message(.serverCertificateUntrusted), "Could not reach the server.")
    }

    // MARK: - Telling offline apart from dropped

    func testBeingOfflineSaysSo() {
        XCTAssertEqual(message(.notConnectedToInternet), "No connection.")
    }

    func testADroppedConnectionIsNotCalledBeingOffline() {
        // A QUIC drop mid request is not the same as having no signal, and
        // saying it is sends people to check a wifi that is working.
        let text = message(.networkConnectionLost)
        XCTAssertFalse(text.contains("No connection"))
        XCTAssertTrue(text.contains("Try again"))
    }

    func testATimeoutSaysTheServerWasSlow() {
        XCTAssertEqual(message(.timedOut), "The server took too long.")
    }

    func testAnythingElseFallsBackToSomethingHonest() {
        XCTAssertEqual(message(.badServerResponse), "Could not reach the server.")
    }

    // MARK: - Not a URL error

    func testANonNetworkErrorKeepsItsOwnMessage() {
        struct Nope: LocalizedError {
            var errorDescription: String? { "card_limit_reached" }
        }
        XCTAssertEqual(Net.describe(Nope()), "card_limit_reached")
    }

    // MARK: - Retrying

    func testADroppedConnectionIsWorthRetrying() {
        XCTAssertTrue(Net.isWorthRetrying(URLError(.networkConnectionLost)))
        XCTAssertTrue(Net.isWorthRetrying(URLError(.timedOut)))
    }

    func testABadCertificateIsNotWorthRetrying() {
        // Nothing about trying again fixes a wifi that wants a login, and
        // three silent attempts only make the failure slower to appear.
        XCTAssertFalse(Net.isWorthRetrying(URLError(.serverCertificateUntrusted)))
        XCTAssertFalse(Net.isWorthRetrying(URLError(.secureConnectionFailed)))
    }
}
