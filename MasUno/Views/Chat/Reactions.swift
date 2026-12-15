import SwiftUI

/// The reactions under a bubble (1.2): one pill per emoji with how many, yours outlined. Tapping
/// one adds yours or takes it back. The bubble's VoiceOver element speaks them and has the actions.
struct ReactionPills: View {
    /// An emoji and who used it, in the order it was first used.
    struct Group: Identifiable, Equatable {
        var emoji: String
        var count: Int
        var isMine: Bool

        var id: String { emoji }
    }

    var groups: [Group]
    var tint: Color
    var onTap: (String) -> Void

    static func groups(_ reactions: [ChatReaction], me: UUID?) -> [Group] {
        var groups: [Group] = []
        for reaction in reactions {
            let isMine = reaction.id == me
            if let index = groups.firstIndex(where: { $0.emoji == reaction.emoji }) {
                groups[index].count += 1
                groups[index].isMine = groups[index].isMine || isMine
            } else {
                groups.append(Group(emoji: reaction.emoji, count: 1, isMine: isMine))
            }
        }
        return groups
    }

    /// "Reactions: 👍 2, 🔥 1. You reacted 👍."
    static func spoken(_ groups: [Group]) -> String? {
        guard !groups.isEmpty else { return nil }
        let list = groups.map { "\($0.emoji) \($0.count)" }.joined(separator: ", ")
        var text = String.app("Reactions: \(list)")
        if let mine = groups.first(where: \.isMine) { text += ". " + String.app("You reacted \(mine.emoji)") }
        return text
    }

    var body: some View {
        // Wraps only when it must: a flow takes the whole width, which would pull yours to the left.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { pills }
            FlowLayout(spacing: 5) { pills }
        }
    }

    private var pills: some View {
        ForEach(groups) { group in
            Button { onTap(group.emoji) } label: {
                HStack(spacing: 4) {
                    Text(verbatim: group.emoji)
                    if group.count > 1 {
                        Text(verbatim: "\(group.count)")
                            .font(.rounded(.caption, .bold))
                            .foregroundStyle(Theme.ink)
                            .monospacedDigit()
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .frame(minHeight: 28)
                .background(group.isMine ? AnyShapeStyle(tint.opacity(0.3)) : AnyShapeStyle(Theme.card), in: .capsule)
                .overlay {
                    Capsule().strokeBorder(group.isMine ? tint : Theme.hairline, lineWidth: group.isMine ? 1.5 : 1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// The emoji row at the top of a message's menu.
struct ReactionPalette: View {
    /// The one you already used; choosing it again takes it back.
    var mine: String?
    var onPick: (String) -> Void

    var body: some View {
        ControlGroup {
            ForEach(ChatReaction.choices, id: \.self) { emoji in
                Button { onPick(emoji) } label: {
                    Label {
                        Text(verbatim: emoji)
                    } icon: {
                        Image(uiImage: Self.image(emoji, isMine: emoji == mine))
                    }
                }
            }
        }
        .controlGroupStyle(.palette)
    }

    /// A menu's palette only shows images. Yours sits on a gray circle.
    private static func image(_ emoji: String, isMine: Bool) -> UIImage {
        let size = CGSize(width: 34, height: 34)
        return UIGraphicsImageRenderer(size: size).image { context in
            if isMine {
                UIColor.systemGray.withAlphaComponent(0.35).setFill()
                context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
            }
            let text = NSAttributedString(string: emoji, attributes: [.font: UIFont.systemFont(ofSize: 24)])
            let bounds = text.size()
            text.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2))
        }
        .withRenderingMode(.alwaysOriginal)
    }
}
