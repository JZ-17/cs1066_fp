import SwiftUI

/// Describe a deck, get a deck.
///
/// One box, not a topic and a separate list of instructions. "90s cartoons,
/// nothing after 1999" is a single thought and splitting it into two fields
/// makes the player do work the model is happy to do instead. The server
/// names the deck from whatever they wrote.
///
/// The work happens on the server: two model calls and a write, usually
/// around ten seconds. They wait here rather than being sent away, because a
/// deck that turns up later is harder to explain than one that takes a moment.
struct GenerateDeckSheet: View {

    /// Making a deck, or adding to one that exists.
    ///
    /// The same screen either way, because it is the same question: describe
    /// what you want and say how many. Only the limits and the wording move.
    enum Mode: Equatable {
        case newDeck
        case addTo(StoredDeck)
    }

    @Bindable var library: DeckLibrary

    var mode: Mode = .newDeck

    /// Handed the deck's id, so the caller can open it.
    let onFinished: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    /// What a deck can hold in total.
    private static let ceiling = 100

    /// How many words this particular run may ask for.
    ///
    /// A deck of 95 can take 5 more, so the slider stops at 5. Letting
    /// someone ask for 100 and then telling them no afterwards would be a
    /// worse way to say the same thing.
    private var wordRange: ClosedRange<Int> {
        switch mode {
        case .newDeck:
            return 1...Self.ceiling
        case .addTo(let deck):
            return 1...max(1, library.roomLeft(in: deck))
        }
    }

    private var existingDeck: StoredDeck? {
        if case .addTo(let deck) = mode { return deck }
        return nil
    }

    private var isFull: Bool {
        guard let deck = existingDeck else { return false }
        return library.roomLeft(in: deck) == 0
    }

    @State private var prompt = ""
    @State private var count = 30
    @State private var working = false
    @State private var errorMessage: String?

    /// What is in the count box while it is being typed in, and what to go
    /// back to if the player leaves it somewhere impossible.
    @State private var countText = ""
    @State private var countBeforeEditing = 30
    @State private var rejected = false

    @FocusState private var focus: Field?

    private enum Field: Hashable { case prompt, count }

    private var trimmed: String {
        prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var ready: Bool {
        trimmed.count >= 3 && !working && library.hasAllowance && !isFull
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if working { waiting } else { form }
                }
                .padding(22)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { Theme.backdrop }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(existingDeck == nil ? "Generate a Deck" : "Add More Words")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.starlight.opacity(working ? 0.25 : 0.7))
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    // Leaving would not stop the server, and the deck would
                    // appear later with nothing to explain it.
                    .disabled(working)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focus = nil }
                        .font(Theme.label(17))
                        .foregroundStyle(Theme.signal)
                }
            }
            .task {
                clampToRoom()
                await library.refreshQuota()
            }
            .spacePanel("Could not make it", message: $errorMessage)
        }
        .interactiveDismissDisabled(working)
    }

    // MARK: While it runs

    private var waiting: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 40)
            CrewLoader(label: existingDeck == nil ? "WRITING YOUR DECK" : "WRITING NEW WORDS")
            VStack(spacing: 6) {
                Text("Thinking up \(count) words")
                    .font(Theme.label(16))
                    .foregroundStyle(Theme.starlight.opacity(0.75))
                Text("Then checking every hint. Usually about ten seconds.")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Theme.starlight.opacity(0.5))
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 40)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Before it runs

    private var form: some View {
        VStack(alignment: .leading, spacing: 22) {
            promptBox
            countRow
            generateButton
            contentWarning
            allowanceBar
        }
    }

    private var promptBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(existingDeck == nil
                 ? "WHAT SHOULD THE DECK BE ABOUT"
                 : "WHAT SHOULD IT ADD")
                .font(Theme.label(12))
                .tracking(3)
                .foregroundStyle(Theme.starlight.opacity(0.5))

            TextField(
                "",
                text: $prompt,
                prompt: Text(existingDeck == nil
                             ? "90s cartoons, nothing after 1999"
                             : "more of the same, but desserts")
                    .foregroundColor(Theme.starlight.opacity(0.3)),
                axis: .vertical
            )
            .lineLimit(3...6)
            .font(Theme.label(16))
            .foregroundStyle(Theme.starlight)
            .tint(Theme.signal)
            .autocorrectionDisabled()
            .focused($focus, equals: .prompt)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(Theme.deepSpace.opacity(focus == .prompt ? 0.8 : 0.55))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        focus == .prompt ? Theme.beacon.opacity(0.9) : Theme.starlight.opacity(0.18),
                        lineWidth: focus == .prompt ? 2 : 1
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(Theme.quick, value: focus)

            Text(promptAdvice)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var countRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("WORDS")
                    .font(Theme.label(12))
                    .tracking(3)
                    .foregroundStyle(Theme.starlight.opacity(0.5))
                Spacer()
                countField
            }

            Slider(
                value: Binding(
                    get: { Double(count) },
                    set: { count = Int($0.rounded()) }
                ),
                in: Double(wordRange.lowerBound)...Double(wordRange.upperBound),
                step: 1
            )
            .tint(Theme.beacon)
            .disabled(focus == .count)

            Text(countAdvice)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.45))
        }
    }

    /// Tap the number to type one.
    ///
    /// A number outside the range springs back to what it was rather than
    /// being clamped. Clamping silently changes what someone asked for;
    /// springing back says plainly that it did not take.
    private var countField: some View {
        TextField("", text: $countText)
            .font(Theme.label(18))
            .foregroundStyle(Theme.deepSpace)
            .multilineTextAlignment(.center)
            .keyboardType(.numberPad)
            .focused($focus, equals: .count)
            .frame(width: 64, height: 38)
            .background(Theme.visor)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        rejected ? Theme.alert : Theme.deepSpace.opacity(0.25),
                        lineWidth: rejected ? 2 : 1
                    )
            )
            .scaleEffect(rejected ? 1.08 : 1)
            .onChange(of: focus) { _, now in
                if now == .count {
                    countBeforeEditing = count
                    countText = "\(count)"
                } else {
                    commitCount()
                }
            }
            .onChange(of: count) { _, value in
                if focus != .count { countText = "\(value)" }
            }
            .onAppear { countText = "\(count)" }
    }

    private func commitCount() {
        let typed = Int(countText.filter(\.isNumber))
        if let typed, wordRange.contains(typed) {
            count = typed
        } else {
            // Spring back, and say so.
            count = countBeforeEditing
            countText = "\(countBeforeEditing)"
            withAnimation(Theme.bouncy) { rejected = true }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation(Theme.smooth) { rejected = false }
            }
        }
    }

    private var promptAdvice: String {
        guard let deck = existingDeck else {
            return "Say it however you like. Narrow beats broad: “kitchen gadgets” works, “stuff” does not."
        }
        let room = library.roomLeft(in: deck)
        if room == 0 {
            return "“\(deck.name)” is full. A deck holds \(Self.ceiling) words."
        }
        return "“\(deck.name)” has \(deck.cards.count). There is room for \(room) more. "
            + "It will not repeat a word already in there."
    }

    private var countAdvice: String {
        if rejected {
            return "Pick a number from \(wordRange.lowerBound) to \(wordRange.upperBound)."
        }
        if existingDeck != nil {
            return count == 1
                ? "One more word."
                : "\(count) more words, on top of what is already there."
        }
        switch count {
        case ..<8:  return "Enough to try an idea out, not to play a night on."
        case ..<70: return "Plenty for a few rounds."
        default:    return "A big deck takes longer and uses more of your allowance."
        }
    }

    private var generateButton: some View {
        Button { generate() } label: {
            Label(existingDeck == nil ? "Generate" : "Add Words",
                  systemImage: "wand.and.stars")
                .font(Theme.label(17))
                .foregroundStyle(Theme.deepSpace)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(ready ? AnyShapeStyle(Theme.visor) : AnyShapeStyle(Theme.hull))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .glow(Theme.beacon, radius: 16, strength: ready ? 0.8 : 0)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .pressable()
        .disabled(!ready)
        .opacity(ready ? 1 : 0.5)
    }

    /// Says plainly that a machine wrote it.
    ///
    /// Kept on the screen rather than behind a one time box they tap through
    /// and forget. It is short, it is above the allowance, and it is there
    /// every time they ask for a deck, which is the only moment it means
    /// anything.
    private var contentWarning: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.warning.opacity(0.9))
                .padding(.top, 1)

            Text("An AI writes these decks. It can get things wrong, or write "
                 + "something rude or offensive. Read a deck before you play "
                 + "it. You use what it makes at your own risk.")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.starlight.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.warning.opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: The allowance
    //
    // Shown as a bar rather than a number of decks, because a deck of 10
    // words and a deck of 100 cost wildly different amounts and "2 decks
    // left" would be a lie either way.

    private var allowanceBar: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: library.hasAllowance
                      ? "gauge.with.dots.needle.33percent"
                      : "gauge.with.dots.needle.0percent")
                    .font(.system(size: 12, weight: .bold))
                Text(allowanceText)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
            }
            .foregroundStyle(library.hasAllowance ? Theme.starlight.opacity(0.55) : Theme.warning)

            if let left = library.allowanceLeft {
                TaskBar(progress: left, height: 8)
            }
        }
    }

    private var allowanceText: String {
        guard let left = library.allowanceLeft else { return "Checking today's allowance." }
        if left <= 0 { return "Out of generator budget for today. It refills over the next day." }
        return "\(Int(left * 100))% of today's generator budget left."
    }

    private func generate() {
        focus = nil
        working = true
        Task {
            do {
                let id: UUID
                if let deck = existingDeck {
                    try await library.addGeneratedCards(
                        to: deck.id, prompt: trimmed, count: count
                    )
                    id = deck.id
                } else {
                    id = try await library.generateDeck(prompt: trimmed, count: count)
                }
                working = false
                onFinished(id)
                dismiss()
            } catch {
                working = false
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Keeps the asked for number inside what will actually fit.
    ///
    /// A deck with room for 5 should not open this screen showing 30.
    private func clampToRoom() {
        if count > wordRange.upperBound { count = wordRange.upperBound }
        if count < wordRange.lowerBound { count = wordRange.lowerBound }
        countText = "\(count)"
    }
}
