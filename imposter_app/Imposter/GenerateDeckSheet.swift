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

    @Bindable var library: DeckLibrary

    /// Handed the new deck's id, so the caller can open it.
    let onFinished: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    private static let wordRange = 1...100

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

    private var ready: Bool { trimmed.count >= 3 && !working && library.hasAllowance }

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
            .navigationTitle("Generate a Deck")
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
            .task { await library.refreshQuota() }
            .alert("Could not make it", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(working)
    }

    // MARK: While it runs

    private var waiting: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 40)
            CrewLoader(label: "WRITING YOUR DECK")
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
            allowanceBar
        }
    }

    private var promptBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("WHAT SHOULD THE DECK BE ABOUT")
                .font(Theme.label(12))
                .tracking(3)
                .foregroundStyle(Theme.starlight.opacity(0.5))

            TextField(
                "",
                text: $prompt,
                prompt: Text("90s cartoons, nothing after 1999")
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

            Text("Say it however you like. Narrow beats broad: “kitchen gadgets” works, “stuff” does not.")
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
                in: Double(Self.wordRange.lowerBound)...Double(Self.wordRange.upperBound),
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
        if let typed, Self.wordRange.contains(typed) {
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

    private var countAdvice: String {
        if rejected {
            return "Pick a number from \(Self.wordRange.lowerBound) to \(Self.wordRange.upperBound)."
        }
        switch count {
        case ..<8:  return "Enough to try an idea out, not to play a night on."
        case ..<70: return "Plenty for a few rounds."
        default:    return "A big deck takes longer and uses more of your allowance."
        }
    }

    private var generateButton: some View {
        Button { generate() } label: {
            Label("Generate", systemImage: "wand.and.stars")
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
                let id = try await library.generateDeck(prompt: trimmed, count: count)
                working = false
                onFinished(id)
                dismiss()
            } catch {
                working = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
