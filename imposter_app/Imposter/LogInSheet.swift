import SwiftUI

/// Getting back into an account you already have.
///
/// Two steps on one screen: ask for the email, then wait for what it sends.
///
/// The plan was a six digit code, because a link has to be opened on the
/// phone running the app and people read their email wherever they read their
/// email. Supabase will not allow it: email templates are locked to the
/// defaults unless the project runs its own SMTP, and the default log in
/// email carries a link and nothing else.
///
/// So the link is the way in, and the code box stays for the day SMTP is set
/// up, which is also what the deletion warning emails need. It is honest
/// about which one is actually arriving today.
struct LogInSheet: View {

    @Bindable var account: Account
    @Bindable var library: DeckLibrary

    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var code = ""
    @State private var errorMessage: String?
    @FocusState private var typing: Field?

    private enum Field { case email, code }

    private var emailReady: Bool {
        Account.looksLikeAnEmail(
            address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ) && !account.busy
    }

    private var codeReady: Bool {
        Account.codeLength.contains(code.filter(\.isNumber).count) && !account.busy
    }

    /// Decks on the anonymous account being left behind.
    ///
    /// Signing in swaps which account the app is holding. Anything made while
    /// signed out belongs to the old one and does not come along, and finding
    /// that out afterwards is the worst time to find it out.
    private var strandedDecks: Int {
        account.isSignedUp ? 0 : library.stored.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if account.awaitingLogin == nil {
                        askForEmail
                    } else {
                        askForCode
                    }
                }
                .padding(22)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { Theme.backdrop }
            .navigationTitle("Log In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        account.cancelLogin()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.starlight.opacity(0.7))
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("Close")
                }
            }
            .spacePanel("Could not log in", message: $errorMessage)
        }
    }

    // MARK: Step one

    private var askForEmail: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Type the email on your account. We will send you a code.")
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)

            TextField("", text: $address,
                      prompt: Text("you@example.com")
                        .foregroundColor(Theme.starlight.opacity(0.3)))
                .font(Theme.label(17))
                .foregroundStyle(Theme.starlight)
                .tint(Theme.signal)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($typing, equals: .email)
                .padding(14)
                .background(Theme.deepSpace.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(typing == .email
                                      ? Theme.beacon.opacity(0.9)
                                      : Theme.starlight.opacity(0.18),
                                      lineWidth: typing == .email ? 2 : 1)
                )

            if strandedDecks > 0 {
                warning("""
                    You have \(strandedDecks) deck\(strandedDecks == 1 ? "" : "s") \
                    on this phone that are not saved to an account. Logging in \
                    swaps accounts, so they will not come with you.
                    """)
            }

            button("Send Me a Code", enabled: emailReady) {
                Task {
                    do { try await account.sendLoginCode(to: address) }
                    catch { errorMessage = error.localizedDescription }
                }
            }
        }
    }

    // MARK: Step two

    private var askForCode: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Check \(account.awaitingLogin ?? "") and tap the link "
                     + "we sent. Open it on this phone and you are back in.")
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.starlight.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)

                Text("The link only works on the phone with the app on it. "
                     + "Reading your email somewhere else? Forward it here "
                     + "first. It is good for one hour.")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.starlight.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("OR, IF YOUR EMAIL HAS A CODE")
                .font(Theme.label(11))
                .tracking(2.5)
                .foregroundStyle(Theme.starlight.opacity(0.38))
                .padding(.top, 6)

            TextField("", text: $code,
                      prompt: Text("code")
                        .foregroundColor(Theme.starlight.opacity(0.25)))
                .font(Theme.display(30))
                .foregroundStyle(Theme.starlight)
                .multilineTextAlignment(.center)
                .tracking(8)
                .tint(Theme.signal)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($typing, equals: .code)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
                .background(Theme.deepSpace.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Theme.beacon.opacity(0.7), lineWidth: 1.5)
                )
                .onChange(of: code) { _, now in
                    // Numbers only. The cap is the longest a code can be, not
                    // six: truncating at six would quietly cut the last two
                    // digits off every code this project actually sends.
                    let digits = String(
                        now.filter(\.isNumber).prefix(Account.codeLength.upperBound)
                    )
                    if digits != now { code = digits }
                }

            button("Log In", enabled: codeReady) {
                Task {
                    do {
                        try await account.logIn(code: code)
                        await library.refresh()
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }

            Button {
                code = ""
                account.cancelLogin()
            } label: {
                Text("Use a different email")
                    .font(Theme.label(15))
                    .foregroundStyle(Theme.signal.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
            }

            Text("A code only arrives once this project sends its own email. "
                 + "Until then the link above is the way in.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.4))
                .fixedSize(horizontal: false, vertical: true)
        }
        // Not focused on open any more. The link is the path that works
        // today, and a keyboard springing up points at the one that does not.
    }

    // MARK: Pieces

    private func warning(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.warning)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.warning.opacity(0.25), lineWidth: 1)
        )
    }

    private func button(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if account.busy {
                    ProgressView().tint(Theme.deepSpace)
                } else {
                    Text(title).font(Theme.label(17))
                }
            }
            .foregroundStyle(Theme.deepSpace)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(enabled ? AnyShapeStyle(Theme.visor) : AnyShapeStyle(Theme.hull))
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            .glow(Theme.beacon, radius: 14, strength: enabled ? 0.7 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .pressable()
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }
}
