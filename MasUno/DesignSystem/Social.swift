import SwiftUI

/// The tag beside someone's name (1.2): "Setter", "Net captain 🏐". Their own words, so never
/// translated or uppercased, and muted so it can't pass for Host.
struct FlairTag: View {
    var text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(verbatim: text)
            .font(.rounded(.caption2, .bold))
            .foregroundStyle(Theme.muted)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.separator, in: .capsule)
    }
}

extension View {
    /// A green dot on someone's token while they have the app open (1.2). VoiceOver hears it in
    /// words where the token is.
    func activeDot(_ isActive: Bool, size: CGFloat = 11) -> some View {
        overlay(alignment: .bottomTrailing) {
            if isActive {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: size, height: size)
                    .padding(2)
                    .background(Theme.card, in: .circle)
                    .offset(x: 2, y: 2)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension ChatMember {
    /// "Active now", "Active 25 min ago"; nil when it isn't known.
    func activityText(now: Date = .now) -> String? {
        if isActive(now: now) { return String.app("Active now") }
        guard let lastActiveAt else { return nil }
        return String.app("Active \(EventFormat.countdown(to: now, from: lastActiveAt)) ago")
    }
}
