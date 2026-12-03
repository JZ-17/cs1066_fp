import SwiftUI

/// Everything about the account in one place: who you are, how to keep your
/// decks, and how to get rid of them.
struct ProfileView: View {

    @Bindable var account: Account
    @Bindable var library: DeckLibrary

    @State private var signingUp = false
    @State private var loggingIn = false
    @State private var confirmingSignOut = false
    @State private var confirmingDelete = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {

                Text("Profile")
                    .font(Theme.display(34))
                    .foregroundStyle(Theme.visor)
                    .glow(Theme.beacon, radius: 16)
                    .belowNavigationBar()

                statusCard

                if account.isSignedUp {
                    row(
                        icon: "rectangle.portrait.and.arrow.right",
                        title: "Log Out",
                        detail: "Sign back in any time to get your decks back.",
                        tint: Theme.starlight
                    ) { confirmingSignOut = true }
                } else {
                    row(
                        icon: "envelope.fill",
                        title: "Save My Decks",
                        detail: "Add an email so your decks survive a new phone.",
                        tint: Theme.signal
                    ) { signingUp = true }

                    row(
                        icon: "arrow.right.to.line",
                        title: "Log In",
                        detail: "Already saved your decks? Get them back here.",
                        tint: Theme.beacon
                    ) { loggingIn = true }
                }

                row(
                    icon: "trash.fill",
                    title: "Delete Account",
                    detail: "Erases your decks and everything in them, for good.",
                    tint: Theme.alert
                ) { confirmingDelete = true }

                Spacer(minLength: 40)
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background { Theme.backdrop }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .spaceBackButton()
        .task { await account.refresh() }
        .sheet(isPresented: $signingUp) {
            SignUpSheet(account: account)
        }
        .sheet(isPresented: $loggingIn) {
            LogInSheet(account: account, library: library)
        }
        .confirmationDialog("Log out?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Log Out", role: .destructive) {
                Task { await run { try await account.signOut() } }
            }
            Button("Stay", role: .cancel) { }
        } message: {
            Text("Your decks stay safe. Sign back in with \(account.email ?? "your email") to see them again.")
        }
        .confirmationDialog(
            "Delete your account?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Everything", role: .destructive) {
                Task { await run { try await account.deleteAccount() } }
            }
            Button("Keep My Account", role: .cancel) { }
        } message: {
            Text(account.isSignedUp
                 ? "Every deck you have made is erased. This cannot be undone."
                 : "Every deck you have made is erased. You have no email on this account, so there is no way to get any of it back.")
        }
        .spacePanel("Something went wrong", message: $errorMessage)
    }

    private func run(_ work: () async throws -> Void) async {
        do { try await work() } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Pieces

    private var statusCard: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: account.isSignedUp ? "checkmark.seal.fill" : "iphone")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.deepSpace)
                .frame(width: 46, height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(account.isSignedUp ? AnyShapeStyle(Theme.visor) : AnyShapeStyle(Theme.warning))
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(account.isSignedUp ? "Saved" : "This phone only")
                    .font(Theme.label(18))
                    .foregroundStyle(Theme.starlight)

                Text(statusDetail)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.starlight.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Theme.hull.opacity(0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.starlight.opacity(0.1), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var statusDetail: String {
        if let email = account.email, account.isSignedUp {
            return "Signed in as \(email). Your decks follow you to any phone."
        }
        if let pending = account.awaitingConfirmation {
            return "Check \(pending) and tap the link to finish. Until then this account is still phone only."
        }
        return "Your decks live on this phone's account. Lose the phone and they are gone, because there is nothing to prove they were yours."
    }

    private func row(
        icon: String,
        title: String,
        detail: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Theme.hull.opacity(0.8))
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Theme.label(17))
                        .foregroundStyle(tint)
                    Text(detail)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.starlight.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
            }
            .padding(14)
            .background(Theme.hull.opacity(0.35))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(tint.opacity(0.25), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .pressable(scale: 0.98, dims: true)
        .disabled(account.busy)
    }
}
