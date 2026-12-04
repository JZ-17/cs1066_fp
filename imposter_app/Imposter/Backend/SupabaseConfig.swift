import Foundation

/// Where the app talks to Supabase.
///
/// The publishable key is meant to ship inside the app. It gets you as far as
/// the door and no further. Which rows you can actually read is decided by the
/// row level security policies in supabase/migrations, which pin every deck to
/// the account that made it.
///
/// The secret key is a different thing entirely. It ignores every one of those
/// policies, so it must never appear in this file, in the app, or in git. It
/// lives in `supabase secrets set` and is only ever read by an Edge Function.
enum SupabaseConfig {

    static let url = URL(string: "https://ckivudtwicyyikslzlfo.supabase.co")!

    /// Project Settings > API > publishable key, starting with `sb_publishable_`.
    static let publishableKey = "sb_publishable_TxTcW5CcRNHyfKI6R_aYAA_u-3Hzzmg"

    /// The custom scheme the app answers on.
    ///
    /// Registered in Info.plist. Only a device with the app installed knows
    /// what this means, which is why it is no longer what Supabase is told to
    /// redirect to.
    static let appCallback = URL(string: "edu.harvard.cs1066.imposter://auth-callback")!

    /// Where a confirmation link is sent.
    ///
    /// A real web page, not the scheme above. An email gets opened wherever
    /// the person reads their mail, and that is usually not the phone with
    /// the app on it. A browser handed a custom scheme it does not know shows
    /// a blank page, so the confirmation would work and look broken.
    ///
    /// This page forwards into the app when the app is there, and explains
    /// itself when it is not. It has to be on the project's allow list under
    /// Authentication > URL Configuration, or Supabase ignores it and falls
    /// back to the Site URL.
    static let authCallback = url.appendingPathComponent("functions/v1/auth-landing")

    /// Which errand the link is running.
    ///
    /// Supabase sends the same shaped redirect either way and does not say
    /// which it was, so the landing page cannot tell a first time
    /// confirmation from someone signing back in. It said "email confirmed"
    /// to both, which is wrong half the time and confusing exactly when
    /// somebody is already unsure whether it worked.
    ///
    /// We own redirectTo, so the answer goes in it. Supabase appends its own
    /// parameters and leaves ours alone.
    enum AuthFlow: String {
        case confirm    // attaching an email for the first time
        case login      // getting back into an account

        var callback: URL {
            var parts = URLComponents(
                url: SupabaseConfig.authCallback, resolvingAgainstBaseURL: false
            )!
            parts.queryItems = [URLQueryItem(name: "flow", value: rawValue)]
            return parts.url!
        }
    }

    /// False until the key above is filled in.
    ///
    /// The app checks this before it tries to reach the network. Without it, a
    /// fresh clone of the repo would hang on a doomed request at launch. With
    /// it, the game still plays on the three built in decks and only the
    /// custom deck features are switched off.
    static var isConfigured: Bool {
        !publishableKey.hasPrefix("PASTE_") && !publishableKey.isEmpty
    }
}
