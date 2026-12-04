import SwiftUI

/// Settings › Send feedback: what it's about, in your own words, then "Thanks!". Built like the
/// report sheet; only the masUNO team sees it, with the build and device attached.
struct FeedbackSheet: View {
    @Environment(GameStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var kind: FeedbackKind?
    @State private var message = ""
    @State private var isSent = false
    @State private var isSending = false
    @State private var errorMessage: String?
    @FocusState private var messageIsFocused: Bool

    private static let messageLimit = 1000

    private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                SheetHeader(title: Text("Send feedback"), subtitle: Text("Only the masUNO team sees this.")) { dismiss() }
                    .padding(.bottom, 4)

                ForEach(FeedbackKind.allCases) { option in
                    OptionRow(title: option.title, isSelected: kind == option) {
                        kind = option
                        messageIsFocused = true
                    }
                }

                TextField(kind?.placeholder ?? String.app("Tell us anything"), text: $message, axis: .vertical)
                    .lineLimit(4...8)
                    .font(.rounded(.callout))
                    .foregroundStyle(Theme.ink)
                    .focused($messageIsFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .cardSurface(radius: 16)
                    .padding(.top, 4)
                    .accessibilityIdentifier("feedback-message")
                    .onChange(of: message) {
                        if message.count > Self.messageLimit { message = String(message.prefix(Self.messageLimit)) }
                    }

                Text("We'll include your app version and iPhone model.")
                    .font(.rounded(.footnote))
                    .foregroundStyle(Theme.muted)

                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .font(.rounded(.caption))
                        .foregroundStyle(Theme.error)
                }

                WorkingButton("Send feedback", isWorking: isSending) { Task { await send() } }
                    .disabled(kind == nil || trimmed.isEmpty)
                    .keyboardShortcut(.defaultAction) // Return on a hardware keyboard (A11Y-20).
                    .padding(.top, 8)
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 22)
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .sheetChrome(detents: [.height(560), .large])
        .dialog(isPresented: $isSent, isDismissable: false) {
            DialogCard(
                systemImage: "heart",
                title: Text("Thanks for the feedback"),
                message: Text("The masUNO team reads every message. It helps us make the app better."),
                confirm: DialogAction("Done") { dismiss() }
            )
        }
    }

    private func send() async {
        guard let kind, !trimmed.isEmpty else { return }
        isSending = true
        defer { isSending = false }
        do {
            try await store.sendFeedback(kind, message: trimmed)
            errorMessage = nil
            messageIsFocused = false
            isSent = true
        } catch {
            guard !OperationCancellation.isCancellation(error) else { return }
            let message = (error as? DomainError ?? .offline).message
            errorMessage = message
            Announce.post(message, priority: .high)
        }
    }
}
