import SwiftUI

/// Who reacted to a message and, for one of yours, who has read it (1.2).
struct MessageInfoSheet: View {
    @Environment(GameStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let message: ChatMessage
    let viewModel: ChatViewModel

    /// The message as it is now: reactions and receipts move while this is open.
    /// Worked out outside `body`, with explicit types, because Xcode 26's type checker
    /// gives up on the whole body when these sit in it as local lets.
    private var current: ChatMessage {
        viewModel.messages.first { $0.id == message.id } ?? message
    }

    private var people: [PersonSummary] {
        store.attendees(of: message.gameID).map { $0.person }
    }

    private func whoRead(_ message: ChatMessage, among people: [PersonSummary]) -> [PersonSummary] {
        people.filter { store.member($0.id, of: message.gameID)?.hasRead(message) == true }
    }

    /// The reactor as the chat knows them now, or as the reaction came in.
    private func person(for reaction: ChatReaction, among people: [PersonSummary]) -> PersonSummary {
        people.first { $0.id == reaction.id } ?? reaction.person
    }

    var body: some View {
        let shown: ChatMessage = current
        let isMine: Bool = shown.sender.id == store.profile?.id
        let reactions: [ChatReaction] = viewModel.reactions(to: shown, in: store)
        let attendees: [PersonSummary] = people
        let readers: [PersonSummary] = whoRead(shown, among: attendees)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SheetHeader(
                    title: Text("Message info"),
                    subtitle: Text(verbatim: "\(EventFormat.dayAndTime(shown.createdAt))")
                ) { dismiss() }

                if isMine, store.profile?.sharesActivity != nil {
                    section("Read by") {
                        if store.profile?.sharesActivity == false {
                            note("Turn on read receipts in Settings to see who's read your messages.")
                        } else if readers.isEmpty {
                            note("No one yet. People who turned off read receipts don't show here.")
                        } else {
                            ForEach(readers) { row($0) { EmptyView() } }
                        }
                    }
                }
                if !reactions.isEmpty {
                    section("Reactions") {
                        ForEach(reactions) { reaction in
                            row(person(for: reaction, among: attendees)) {
                                Text(verbatim: reaction.emoji).font(.title2)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 22)
            .padding(.bottom, 24)
        }
        .sheetChrome(detents: [.medium, .large])
        .task { await store.loadMembers(message.gameID) }
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.rounded(.footnote, .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { rows() }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface()
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.rounded(.subheadline))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
    }

    private func row(_ person: PersonSummary, @ViewBuilder trailing: () -> some View) -> some View {
        let isMe = person.id == store.profile?.id
        return HStack(spacing: 12) {
            PersonAvatar(person: person, size: 34, ring: 0)
            Text(verbatim: isMe ? String.app("You") : person.displayName)
                .font(.rounded(.callout, .bold))
                .foregroundStyle(Theme.ink)
            if let flair = isMe ? store.profile?.flair : person.flair { FlairTag(flair) }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
    }
}
