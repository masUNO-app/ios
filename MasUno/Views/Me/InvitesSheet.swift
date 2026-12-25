import SwiftUI

/// Your invite codes (N37). Since sign-up opened (Dec 15, 2026) anyone with a school email gets in
/// without one. The server approves an account when its email is verified, so a code typed after
/// that isn't recorded: don't promise it shows who joined through you. An unused code can be copied
/// or shared; a used one (from before sign-up opened) stays on the list, muted, with who used it.
struct InvitesSheet: View {
    @Environment(GameStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(
                    title: Text("Invites"),
                    subtitle: Text("Anyone with a school email can join masUNO. No code needed: share it to bring your friends.")
                ) { dismiss() }

                if store.invites.isEmpty {
                    EmptyCard(title: "No invites yet", message: "They may not have loaded.") {
                        Button("Try again") { Task { await store.loadInvites() } }
                            .pill(.secondary)
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(store.invites) { invite in
                            InviteCodeRow(invite: invite)
                            if invite.id != store.invites.last?.id { RowDivider() }
                        }
                    }
                    .padding(.vertical, 4)
                    .cardSurface()
                }
            }
            .padding(.horizontal, Theme.gutter)
            .padding(.top, 22)
            .padding(.bottom, 24)
            .readableColumn()
        }
        .scrollBounceBehavior(.basedOnSize)
        .task { await store.loadInvites() }
        .sheetChrome(detents: [.medium, .large])
    }
}

/// One code, with "Not used yet" or who used it under it. Copy and share only while it's unused.
private struct InviteCodeRow: View {
    var invite: Invite
    @State private var hasCopied = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Copy and Share go under the code at accessibility sizes (A11Y-06).
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))

        layout {
            VStack(alignment: .leading, spacing: 2) {
                // Letter by letter: "ABCD-EFGH" would be read as two words (A11Y-25).
                Text(verbatim: invite.displayCode)
                    .speechSpellsOutCharacters()
                    .font(.system(.title3, design: .rounded, weight: .bold).monospaced())
                    .foregroundStyle(invite.isUsed ? Theme.muted : Theme.ink)
                Text(verbatim: status)
                    .font(.rounded(.footnote))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !invite.isUsed {
                HStack(spacing: 12) { actions }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, typeSize.isAccessibilitySize ? 12 : 0)
        .frame(minHeight: 66)
        .accessibilityElement(children: invite.isUsed ? .combine : .contain)
    }

    @ViewBuilder
    private var actions: some View {
        Button(hasCopied ? "Copied" : "Copy code", systemImage: hasCopied ? "checkmark" : "doc.on.doc") {
            UIPasteboard.general.string = invite.code
            hasCopied = true
            Announce.post(String.app("Copied"))
        }
        .glassCircle()
        .sensoryFeedback(.success, trigger: hasCopied)
        .task(id: hasCopied) {
            guard hasCopied else { return }
            try? await Task.sleep(for: .seconds(2))
            hasCopied = false
        }

        ShareLink(item: shareMessage) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .glassCircle()
    }

    private var status: String {
        guard invite.isUsed else { return String.app("Not used yet") }
        guard let name = invite.redeemedBy else { return String.app("Used") }
        return String.app("Used by \(name)")
    }

    /// "Join me on masUNO! Sign up with your school email: <App Store link>", without the link when
    /// the app doesn't have one. No code: nobody needs one to get in.
    private var shareMessage: String {
        let message = String.app("Join me on masUNO! Sign up with your school email")
        guard let url = AppConfig.inviteURL else { return message + "." }
        return message + ": " + url.absoluteString
    }
}
