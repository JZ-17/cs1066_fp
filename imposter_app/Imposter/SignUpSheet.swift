import SwiftUI

/// The offer to attach an email.
///
/// Worded as keeping your decks rather than signing in, because that is what
/// it actually does. There is no account to log into here, no password, and
/// nothing is gated behind it. The game plays exactly the same either way.
struct SignUpSheet: View {

    @Bindable var account: Account

    @Environment(\.dismiss) private var dismiss

    @State private var address = ""
    @State private var errorMessage: String?
    @FocusState private var typing: Bool

    private var ready: Bool {
        Account.looksLikeAnEmail(
            address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {

                    if let pending = account.awaitingConfirmation {
                        sent(to: pending)
                    } else {
                        pitch
                        emailField
                        sendButton
                    }
                }
                .padding(22)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { Theme.backdrop }
            .navigationTitle("Save My Decks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.starlight.opacity(0.7))
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("Close")
                }
            }
            .alert("Could not send it", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: Pieces

    private var pitch: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "envelope.badge.shield.half.filled")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.signal)
                .glow(Theme.beacon, radius: 12, strength: 0.6)
                .padding(.bottom, 2)

            Text("Your decks live on this phone")
                .font(Theme.label(20))
                .foregroundStyle(Theme.starlight)

            Text("Right now there is nothing tying them to you. Get a new phone, or delete the app and reinstall it the wrong way, and they are gone for good.\n\nAdd an email and they follow you anywhere. No password, nothing to remember, and the game plays exactly the same.")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var emailField: some View {
        TextField(
            "",
            text: $address,
            prompt: Text("you@example.com").foregroundColor(Theme.starlight.opacity(0.3))
        )
        .font(Theme.label(17))
        .foregroundStyle(Theme.starlight)
        .tint(Theme.signal)
        .keyboardType(.emailAddress)
        .textContentType(.emailAddress)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .focused($typing)
        .submitLabel(.send)
        .onSubmit { if ready { send() } }
        .padding(.horizontal, 12)
        .padding(.vertical, 13)
        .background(Theme.deepSpace.opacity(typing ? 0.8 : 0.55))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    typing ? Theme.beacon.opacity(0.9) : Theme.starlight.opacity(0.18),
                    lineWidth: typing ? 2 : 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(Theme.quick, value: typing)
    }

    private var sendButton: some View {
        Button { send() } label: {
            HStack(spacing: 8) {
                if account.busy {
                    ProgressView().tint(Theme.deepSpace)
                }
                Text(account.busy ? "Sending" : "Send Me a Link")
                    .font(Theme.label(17))
            }
            .foregroundStyle(Theme.deepSpace)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(ready ? AnyShapeStyle(Theme.visor) : AnyShapeStyle(Theme.hull))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .glow(Theme.beacon, radius: 14, strength: ready ? 0.7 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .pressable()
        .disabled(!ready || account.busy)
        .opacity(ready ? 1 : 0.5)
    }

    private func sent(to address: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.signal)
                .glow(Theme.beacon, radius: 12, strength: 0.6)

            Text("Check your email")
                .font(Theme.label(20))
                .foregroundStyle(Theme.starlight)

            Text("We sent a link to \(address). Tap it and your decks are tied to that address.\n\nNothing changes until you do, so your decks are still phone only for now.")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.65))
                .fixedSize(horizontal: false, vertical: true)

            Button("Done") { dismiss() }
                .font(Theme.label(17))
                .foregroundStyle(Theme.deepSpace)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Theme.visor)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 4)
        }
    }

    private func send() {
        typing = false
        Task {
            do {
                try await account.signUp(email: address)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - The first launch offer

/// Shown once, on the first launch that reaches the home screen.
///
/// A card that slides up over the menu rather than a full screen, with an X,
/// because nothing here is required. Someone who taps the X is never asked
/// again. The game has no login and this must not feel like one.
struct SignUpOffer: View {

    @Bindable var account: Account
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "envelope.badge.shield.half.filled")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.deepSpace)
                    .frame(width: 42, height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.visor)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text("Keep your decks")
                        .font(Theme.label(17))
                        .foregroundStyle(Theme.starlight)
                    Text("Add an email and the decks you make survive a new phone. Optional, and no password.")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.starlight.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.starlight.opacity(0.55))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Theme.deepSpace.opacity(0.6)))
                        .contentShape(Circle())
                }
                .pressable(scale: 0.85, dims: true)
                .accessibilityLabel("Not now")
            }

            Button(action: onOpen) {
                Text("Add an email")
                    .font(Theme.label(15))
                    .foregroundStyle(Theme.deepSpace)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.visor)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .pressable()
        }
        .padding(16)
        .background(Theme.hull.opacity(0.97))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.beacon.opacity(0.35), lineWidth: 1.2)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .lift(radius: 26, y: 12)
        .padding(.horizontal, 18)
        .padding(.bottom, 18)
    }
}
