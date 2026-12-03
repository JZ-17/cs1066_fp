import SwiftUI

struct HomeView: View {

    @State private var appeared = false
    @State private var settings = GameSettings()
    @State private var flow = GameFlow()

    /// Custom decks. Loads from the cache straight away, then refreshes.
    @State private var library = DeckLibrary()

    /// Who the player is. Anonymous until they add an email.
    @State private var account = Account()

    /// The one time offer to keep their decks.
    @State private var showOffer = false

    /// A long lived install may not relaunch for weeks, so coming back to the
    /// foreground counts as being used too.
    @Environment(\.scenePhase) private var scenePhase
    @State private var openingSignUp = false

    var body: some View {
        NavigationStack(path: $flow.path) {
                  ScrollView {
                    VStack(spacing: 0) {
                        header
                            .padding(.top, 52)
                            .padding(.bottom, 44)

                        VStack(spacing: 16) {
                            Button {
                                flow.newGame()
                            } label: {
                                MenuCardFace(
                                    icon: "play.fill",
                                    title: "New Game",
                                    subtitle: "Gather everyone and pass the phone",
                                    prominent: true
                                )
                            }
                            .buttonStyle(PressableCard())

                            NavigationLink(value: Route.library) {
                                MenuCardFace(
                                    icon: "rectangle.stack.fill",
                                    title: "Decks",
                                    subtitle: "Browse, edit, or generate a new one"
                                )
                            }
                            .buttonStyle(PressableCard())
                            NavigationLink {
                                HowToPlayView()
                            } label: {
                                MenuCardFace(
                                    icon: "questionmark.circle.fill",
                                    title: "How to Play",
                                    subtitle: "Rules, roles, and a sample round"
                                )
                            }
                            .buttonStyle(PressableCard())
                            NavigationLink(value: Route.profile) {
                                MenuCardFace(
                                    icon: "person.crop.circle.fill",
                                    title: "Profile",
                                    subtitle: account.isSignedUp
                                        ? "Signed in. Log out or delete your account"
                                        : "Save your decks, or delete your account"
                                )
                            }
                            .buttonStyle(PressableCard())
                        }
                        .padding(.horizontal, 24)
                        .frame(maxWidth: 520)          // keeps iPad from stretching
                        .padding(.bottom, 48)
                    }
                    .frame(maxWidth: .infinity)
                  }
                  .background { Theme.backdrop }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .setup:
                    GameSetupView(settings: settings, flow: flow)
                case .decks:
                    DeckPickerView(settings: settings)
                case .names:
                    PlayerNamesView(settings: settings, flow: flow)
                case .round:
                    if let round = flow.round {
                        RoundFlowView(round: round, flow: flow)
                    }
                case .library:
                    DeckLibraryView(library: library)
                case .customDeck(let id):
                    DeckDetailView(library: library, deckID: id)
                case .profile:
                    ProfileView(account: account, library: library)
                case .builtInDeck(let id):
                    if let deck = Decks.all.first(where: { $0.id == id }) {
                        BuiltInDeckView(deck: deck)
                    }
                }
            }
        }
        .tint(Theme.signal)
        // Above the stack, so it covers the navigation bar too.
        .safeAreaInset(edge: .bottom) {
            if showOffer {
                SignUpOffer(
                    account: account,
                    onOpen: {
                        account.hasSeenOffer = true
                        withAnimation(Theme.smooth) { showOffer = false }
                        openingSignUp = true
                    },
                    onDismiss: {
                        account.hasSeenOffer = true
                        withAnimation(Theme.smooth) { showOffer = false }
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $openingSignUp) {
            SignUpSheet(account: account)
        }
        // The confirmation link reopens the app here.
        .onOpenURL { url in
            Task { await account.handleCallback(url) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await account.markSeen() } }
        }
        .overlay {
            if let exit = flow.leaving {
                AirlockCover(title: exit.title)
                    .transition(.opacity)
            }
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 18)
        .task {
            withAnimation(.easeOut(duration: 0.65)) { appeared = true }
            await library.start()
            settings.setAvailableDecks(library.all)

            await account.refresh()
            // Moves the retention clock. Without it an account that is used
            // every day still looks abandoned.
            await account.markSeen()
            // Only once, only while there is nothing keeping their decks, and
            // only if the backend is actually switched on.
            if SupabaseConfig.isConfigured, !account.hasSeenOffer, !account.isSignedUp {
                withAnimation(Theme.smooth.delay(0.8)) { showOffer = true }
            }
        }
        // Later refreshes, and anything the player makes or deletes.
        .onChange(of: library.stored) {
            settings.setAvailableDecks(library.all)
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            Text("IMPOSTER")
                .font(Theme.display(52))
                .tracking(2)
                .foregroundStyle(Theme.visor)
                .glow(Theme.beacon, radius: 24)

            Text("One of you is bluffing.")
                .font(Theme.label(16))
                .foregroundStyle(Theme.starlight.opacity(0.78))
        }
    }
}

/// Menu row for destinations that are not built yet.
struct MenuCard: View {
    let icon: String
    let title: String
    var subtitle: String = ""
    var prominent: Bool = false

    var body: some View {
        Button {
            // Screens land in later tasks.
        } label: {
            MenuCardFace(icon: icon, title: title, subtitle: subtitle, prominent: prominent)
        }
        .buttonStyle(PressableCard())
    }
}

/// The visual body of a menu row, shared by buttons and navigation links.
struct MenuCardFace: View {

    let icon: String
    let title: String
    var subtitle: String = ""
    var prominent: Bool = false

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(prominent ? Theme.deepSpace : Theme.signal)
                .frame(width: 46, height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(prominent ? Theme.starlight.opacity(0.9) : Theme.hull.opacity(0.85))
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.label(19))
                    .foregroundStyle(prominent ? Theme.deepSpace : Theme.starlight)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(
                            prominent ? Theme.deepSpace.opacity(0.7) : Theme.starlight.opacity(0.6)
                        )
                }
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(
                    prominent ? Theme.deepSpace.opacity(0.55) : Theme.starlight.opacity(0.35)
                )
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
        .background(background)
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.starlight.opacity(prominent ? 0.35 : 0.12), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .lift(radius: prominent ? 26 : 16, y: prominent ? 14 : 8)
        .glow(Theme.beacon, radius: prominent ? 22 : 0, strength: prominent ? 0.8 : 0)
    }

    @ViewBuilder
    private var background: some View {
        if prominent {
            Theme.visor
        } else {
            Theme.hull.opacity(0.55)
        }
    }
}

#Preview {
    HomeView().preferredColorScheme(.dark)
}
