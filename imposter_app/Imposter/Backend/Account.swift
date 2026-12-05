import Foundation
import Observation
import Supabase

/// The one Supabase client the app uses.
///
/// Shared rather than made twice, because two clients would keep two sessions
/// and the deck list could end up belonging to a different account than the
/// one the sign up screen is talking about.
enum Supa {
    static let client: SupabaseClient? = SupabaseConfig.isConfigured
        ? SupabaseClient(
            supabaseURL: SupabaseConfig.url,
            supabaseKey: SupabaseConfig.publishableKey,
            options: SupabaseClientOptions(global: .init(session: session))
          )
        : nil

    /// Supabase sits behind Cloudflare, which offers HTTP/3. QUIC connection
    /// migration is unreliable in the simulator, and a dropped connection
    /// surfaces as URLError -1005 part way through a request.
    ///
    /// There is no public way to refuse an HTTP/3 upgrade the server
    /// advertises, so the fix is to survive the drop rather than prevent it.
    /// That is the right behaviour on a real phone too, where a handover
    /// between wifi and cellular does the same thing.
    private static let session: URLSession = {
        // Ephemeral on purpose. A default configuration writes the server's
        // alt-svc advertisement to disk, so once it has learned that Supabase
        // offers HTTP/3 it keeps choosing it for a day, even across launches.
        // Ephemeral forgets that, so each launch starts over TCP.
        //
        // Nothing is lost by it here: the Supabase session lives in the
        // keychain, not in cookies or the URL cache.
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config)
    }()
}

/// Retries a request that failed in transit.
///
/// Only for errors where trying again can plausibly work. A rejected email or
/// a row that breaks a constraint will fail the same way every time, and
/// retrying those just makes the player wait longer for the same answer.
enum Net {

    static func isWorthRetrying(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .networkConnectionLost,    // -1005, the QUIC drop
             .timedOut,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .cannotFindHost:
            return true
        default:
            return false
        }
    }

    /// Turns a networking failure into a sentence a player can act on.
    ///
    /// The certificate cases are the ones worth separating out. A captive
    /// portal, the sign in page a cafe or a campus puts in front of its wifi,
    /// answers every request with its own certificate so it can show you that
    /// page. The app is right to refuse it: that is exactly what a real
    /// attacker looks like, and the check cannot tell the two apart.
    ///
    /// So the fix is to explain it, never to trust it. Accepting that
    /// certificate would mean accepting one from any network the player is
    /// ever on. "Could not reach the server" sends someone to check whether
    /// the app is broken. "Sign in to this wifi" sends them to the thing that
    /// actually fixes it.
    static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else {
            return error.localizedDescription
        }
        switch urlError.code {
        case .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate,
             .serverCertificateNotYetValid,
             .secureConnectionFailed,
             .appTransportSecurityRequiresSecureConnection:
            return "This wifi wants you to sign in first. Open Safari, log in, then try again."
        case .notConnectedToInternet:
            return "No connection."
        case .networkConnectionLost:
            // Not the same as being offline, and saying so sends people to
            // check their wifi for no reason.
            return "The connection dropped. Try again."
        case .timedOut:
            return "The server took too long."
        case .cannotFindHost, .dnsLookupFailed:
            return "Could not find the server. Check your connection."
        default:
            return "Could not reach the server."
        }
    }

    static func retrying<T>(
        attempts: Int = 3,
        _ work: () async throws -> T
    ) async throws -> T {
        var lastError: Error = URLError(.unknown)

        for attempt in 0..<attempts {
            do {
                return try await work()
            } catch {
                guard isWorthRetrying(error) else { throw error }
                lastError = error
                if attempt < attempts - 1 {
                    // Short backoff. A dropped connection usually comes back
                    // on the next attempt, so this is about not hammering it
                    // rather than waiting anything out.
                    try? await Task.sleep(for: .milliseconds(300 * (attempt + 1)))
                }
            }
        }
        throw lastError
    }
}

/// Who the player is, as far as the server is concerned.
///
/// Everyone starts anonymous. That account is real and owns their decks, but
/// it can only be reached from this phone, because there is nothing to prove
/// who they are with. Adding an email fixes that, and is the only way their
/// decks survive a new phone.
@Observable
final class Account {

    /// Set once an email has been attached and confirmed.
    private(set) var email: String?

    /// True while the account has no email on it.
    private(set) var isAnonymous = true

    /// Set after a sign up request, until they click the link in the email.
    private(set) var awaitingConfirmation: String?

    /// Set after asking to log in, until the code is entered or given up on.
    private(set) var awaitingLogin: String?

    private(set) var busy = false

    var isSignedUp: Bool { email != nil && !isAnonymous }

    /// Whether the first launch offer has been shown. Stored per install, so
    /// someone who dismissed it is not asked again every time they open the
    /// app. Deliberately not on the server: it is a UI detail, not data.
    private static let promptKey = "hasSeenSignUpOffer"

    var hasSeenOffer: Bool {
        get { UserDefaults.standard.bool(forKey: Self.promptKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.promptKey) }
    }

    @MainActor
    func refresh() async {
        guard let client = Supa.client else { return }

        // A confirmation link is clicked in a browser, not in the app, so the
        // session sitting in the keychain still describes the account as it
        // was before. Asking the server for a fresh one is the only way the
        // app finds out the email went through.
        if let renewed = try? await Net.retrying(attempts: 2, {
            try await client.auth.refreshSession()
        }) {
            apply(renewed.user)
            return
        }

        guard let session = try? await client.auth.session else { return }
        apply(session.user)
    }

    private func apply(_ user: User) {
        isAnonymous = user.isAnonymous
        let address = user.email
        email = (address?.isEmpty == false) ? address : nil
        if isSignedUp { awaitingConfirmation = nil }
    }

    // MARK: Signing up

    enum AccountError: LocalizedError {
        case offline
        case badAddress
        case badCode
        case noSuchAccount
        case notWaiting
        case server(String)

        var errorDescription: String? {
            switch self {
            case .offline:         "You need a connection for this."
            case .badAddress:      "That does not look like an email address."
            case .badCode:         "That is not a full code. Check the email again."
            case .noSuchAccount:   "No account uses that email. Check the spelling."
            case .notWaiting:      "Ask for a new code first."
            case .server(let why): why
            }
        }
    }

    /// Tells the server the app was opened today.
    ///
    /// Accounts nobody returns to are deleted: 180 days for an anonymous one,
    /// 365 once an email is attached. Something has to move that clock, and
    /// signing in cannot, because an anonymous player signs in once on first
    /// launch and the session quietly refreshes forever after. They would
    /// look idle while playing every day.
    ///
    /// A heartbeat, so it fails quietly. Missing one does nothing, and a year
    /// of them is a problem the player would rather hear about as a slow
    /// launch than as an error they cannot act on.
    @MainActor
    func markSeen() async {
        guard let client = Supa.client else { return }
        guard (try? await client.auth.session) != nil else { return }
        _ = try? await client.rpc("touch_last_seen").execute()
    }

    /// Attaches an email to the account that already exists.
    ///
    /// This is an upgrade, not a new account. The user id does not change, so
    /// every deck they have made comes with them. That is the whole point: a
    /// fresh sign up would strand their decks on the old anonymous account.
    @MainActor
    func signUp(email address: String) async throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.looksLikeAnEmail(trimmed) else { throw AccountError.badAddress }
        guard let client = Supa.client else { throw AccountError.offline }

        busy = true
        defer { busy = false }

        do {
            _ = try await Net.retrying {
                try await client.auth.update(
                    user: UserAttributes(email: trimmed),
                    redirectTo: SupabaseConfig.AuthFlow.confirm.callback
                )
            }
            // Supabase sends a confirmation link. Nothing changes on the
            // account until they click it.
            awaitingConfirmation = trimmed
        } catch {
            throw AccountError.server(Self.describe(error))
        }
    }

    // MARK: Getting back in
    //
    // Attaching an email was only ever half of it. It made an account
    // reachable in principle and gave nobody a way to actually reach it, so
    // logging out handed you a new anonymous account and left the old one and
    // every deck on it stranded. The Log Out dialog even promised you could
    // sign back in. This is that promise.

    /// Emails a six digit code to an account that already exists.
    ///
    /// shouldCreateUser is false on purpose. The default is to make a new
    /// account for an address nobody has used, which would answer a typo by
    /// silently signing you into an empty account that looks like yours with
    /// everything missing. Far better to say no such account.
    @MainActor
    func sendLoginCode(to address: String) async throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Self.looksLikeAnEmail(trimmed) else { throw AccountError.badAddress }
        guard let client = Supa.client else { throw AccountError.offline }

        busy = true
        defer { busy = false }

        do {
            try await Net.retrying {
                try await client.auth.signInWithOTP(
                    email: trimmed,
                    redirectTo: SupabaseConfig.AuthFlow.login.callback,
                    shouldCreateUser: false
                )
            }
            awaitingLogin = trimmed
        } catch {
            let text = Self.describe(error).lowercased()
            if text.contains("signups not allowed") || text.contains("not found")
                || text.contains("otp_disabled") {
                throw AccountError.noSuchAccount
            }
            throw AccountError.server(Self.describe(error))
        }
    }

    /// Trades the code for the account it belongs to.
    ///
    /// A code rather than only a link, because the link has to be opened on
    /// the phone running the app and email is read wherever people read
    /// email. Six numbers can be carried across from a laptop by hand. The
    /// link still works when it is opened in the right place.
    /// How long a code can be.
    ///
    /// Not a fixed six. The project's otp_length is a server setting and this
    /// one is set to eight, so hard coding six here would have refused every
    /// real code before it was ever sent. The range is wide on purpose and
    /// the server does the deciding.
    static let codeLength = 6...10

    @MainActor
    func logIn(code: String) async throws {
        guard let address = awaitingLogin else { throw AccountError.notWaiting }
        let digits = code.filter(\.isNumber)
        guard Self.codeLength.contains(digits.count) else { throw AccountError.badCode }
        guard let client = Supa.client else { throw AccountError.offline }

        busy = true
        defer { busy = false }

        do {
            let session = try await Net.retrying {
                try await client.auth.verifyOTP(
                    email: address, token: digits, type: .email
                )
            }
            apply(session.user)
            awaitingLogin = nil
            awaitingConfirmation = nil
        } catch {
            throw AccountError.server(Self.describe(error))
        }
    }

    @MainActor
    func cancelLogin() { awaitingLogin = nil }

    /// Signs out and starts a fresh anonymous account.
    ///
    /// Only offered once an email is attached. Signing out of an anonymous
    /// account would throw away the only key to those decks, and the player
    /// would have no way of knowing that until they looked.
    @MainActor
    func signOut() async throws {
        guard let client = Supa.client else { throw AccountError.offline }

        busy = true
        defer { busy = false }

        do {
            try await client.auth.signOut()
            _ = try await client.auth.signInAnonymously()
            email = nil
            isAnonymous = true
            awaitingConfirmation = nil
        } catch {
            throw AccountError.server(Self.describe(error))
        }
    }

    /// Deletes the account and everything it owns, then starts fresh.
    ///
    /// The work happens in a database function, because removing an auth user
    /// needs more privilege than the app's key carries. That function only
    /// ever deletes the caller, so it cannot be pointed at anyone else.
    @MainActor
    func deleteAccount() async throws {
        guard let client = Supa.client else { throw AccountError.offline }

        busy = true
        defer { busy = false }

        do {
            try await Net.retrying { try await client.rpc("delete_my_account").execute() }
            // The old session now points at a user that is gone, so replace it
            // rather than leaving the app holding a dead token.
            try? await client.auth.signOut()
            _ = try await client.auth.signInAnonymously()
            email = nil
            isAnonymous = true
            awaitingConfirmation = nil
        } catch {
            throw AccountError.server(Self.describe(error))
        }
    }

    /// Called when the confirmation link reopens the app.
    ///
    /// The link carries a one time code. Handing it to the SDK trades it for a
    /// session that knows about the new email, which saves waiting for a
    /// refresh to notice.
    @MainActor
    func handleCallback(_ url: URL) async {
        guard let client = Supa.client else { return }
        // The app's own scheme, not the redirect. Those are two different
        // URLs now: Supabase redirects to an https endpoint of ours, and that
        // endpoint is what redirects this scheme back in.
        guard url.scheme == SupabaseConfig.appCallback.scheme else { return }

        if let session = try? await client.auth.session(from: url) {
            apply(session.user)
        } else {
            // The code may already have been spent, or arrived malformed.
            // Asking the server outright still picks up a confirmed email.
            await refresh()
        }
    }

    // MARK: Helpers

    /// Deliberately loose. The only thing a stricter check buys is turning
    /// away people with unusual but valid addresses. The confirmation email
    /// is what actually proves the address works.
    static func looksLikeAnEmail(_ text: String) -> Bool {
        guard !text.contains(" "), text.count >= 5 else { return false }
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }

    private static func describe(_ error: Error) -> String {
        if error is URLError { return Net.describe(error) }
        let text = error.localizedDescription
        // The built in mail sender allows very few messages an hour, and the
        // raw error does not say so.
        if text.lowercased().contains("rate limit") {
            return "Too many emails sent just now. Try again in an hour."
        }
        return text
    }
}
