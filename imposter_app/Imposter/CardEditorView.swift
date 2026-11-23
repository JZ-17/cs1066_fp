import SwiftUI

/// Edit one word and its five hints.
///
/// The same rule the database enforces is checked here first, so a player gets
/// a sentence instead of a 400 from Postgres. The database is still the thing
/// that actually guarantees it.
struct CardEditorView: View {

    let card: StoredCard
    var title: String = "Edit Word"
    let onSave: (StoredCard) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var word: String
    @State private var hints: [String]
    @FocusState private var focused: Field?

    private enum Field: Hashable {
        case word
        case hint(Int)
    }

    init(
        card: StoredCard,
        title: String = "Edit Word",
        onSave: @escaping (StoredCard) -> Void
    ) {
        self.card = card
        self.title = title
        self.onSave = onSave
        _word = State(initialValue: card.word)
        // Open on whatever the card has. A new card starts with one empty
        // box rather than five, so the screen does not look like a form that
        // has to be filled in.
        let existing = Array(card.hints.prefix(DeckLibrary.maxHints))
        _hints = State(initialValue: existing.isEmpty ? [""] : existing)
    }

    /// Blank boxes are not hints, so they do not count towards the total.
    private var usable: Int { DeckLibrary.usableHints(hints).count }

    private var problem: String? {
        if word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "The word cannot be empty."
        }
        return DeckLibrary.problemWithHints(hints)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {

                    field(
                        label: "THE WORD",
                        text: $word,
                        prompt: "Pizza",
                        field: .word
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("HINTS")
                                .font(Theme.label(12))
                                .tracking(3)
                                .foregroundStyle(Theme.starlight.opacity(0.5))
                            Spacer()
                            Text("\(usable) of \(DeckLibrary.maxHints)")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(Theme.starlight.opacity(0.4))
                                .contentTransition(.numericText())
                        }

                        Text("One or two words each. An imposter gets one of these at random, so none of them should give the word away on its own. One is enough, five is the most.")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.starlight.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)

                        ForEach(hints.indices, id: \.self) { index in
                            hintField(index)
                        }

                        if hints.count < DeckLibrary.maxHints {
                            Button {
                                withAnimation(Theme.quick) {
                                    hints.append("")
                                    focused = .hint(hints.count - 1)
                                }
                            } label: {
                                Label("Add a hint", systemImage: "plus.circle.fill")
                                    .font(Theme.label(15))
                                    .foregroundStyle(Theme.signal)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                            }
                            .pressable(scale: 0.96, dims: true)
                        }
                    }

                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.warning)
                            .padding(.top, 2)
                    }
                }
                .padding(22)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background { Theme.backdrop }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.starlight.opacity(0.7))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .font(Theme.label(17))
                        .foregroundStyle(problem == nil ? Theme.signal : Theme.starlight.opacity(0.3))
                        .disabled(problem != nil)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = nil }
                        .font(Theme.label(17))
                        .foregroundStyle(Theme.signal)
                }
            }
        }
    }

    private func save() {
        var edited = card
        edited.word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.hints = DeckLibrary.usableHints(hints)
        onSave(edited)
        dismiss()
    }

    private func field(
        label: String,
        text: Binding<String>,
        prompt: String,
        field: Field
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(Theme.label(12))
                .tracking(3)
                .foregroundStyle(Theme.starlight.opacity(0.5))
            box(text: text, prompt: prompt, field: field)
        }
    }

    private func hintField(_ index: Int) -> some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(Theme.label(13))
                .foregroundStyle(Theme.deepSpace)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.visor))

            box(
                text: $hints[index],
                prompt: "hint \(index + 1)",
                field: .hint(index)
            )

            // The last remaining box stays, because a card with no hint at
            // all is not something that can be saved anyway.
            Button {
                withAnimation(Theme.quick) {
                    focused = nil
                    hints.remove(at: index)
                }
            } label: {
                Image(systemName: "minus.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.starlight.opacity(hints.count > 1 ? 0.45 : 0.12))
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .pressable(scale: 0.85, dims: true)
            .disabled(hints.count <= 1)
        }
        .transition(.softSwap)
    }

    private func box(text: Binding<String>, prompt: String, field: Field) -> some View {
        let isEditing = focused == field
        return TextField(
            "",
            text: text,
            prompt: Text(prompt).foregroundColor(Theme.starlight.opacity(0.3))
        )
        .font(Theme.label(16))
        .foregroundStyle(Theme.starlight)
        .tint(Theme.signal)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .focused($focused, equals: field)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(Theme.deepSpace.opacity(isEditing ? 0.8 : 0.55))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isEditing ? Theme.beacon.opacity(0.9) : Theme.starlight.opacity(0.18),
                    lineWidth: isEditing ? 2 : 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(Theme.quick, value: isEditing)
    }
}
