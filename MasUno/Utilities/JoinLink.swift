import Foundation

/// Discord and WhatsApp group invites in a plan's join details (1.1.1). The server refuses any text
/// with "https://" or "www." in it, so an invite is kept as `discord.gg/abc123` and opened as a link
/// here. Every other link is still refused.
enum JoinLink {
    enum App: Equatable {
        case discord, whatsApp
    }

    /// The host and the invite code; nothing may come right before the host, so `notdiscord.gg`
    /// isn't one.
    private static let invite = try! NSRegularExpression(
        pattern: #"(?<![\w.-])(discord\.gg|discord(?:app)?\.com/invite|chat\.whatsapp\.com)/([A-Za-z0-9_-]+)"#,
        options: .caseInsensitive
    )

    /// The same, with the "https://" or "www." a pasted invite usually has.
    private static let pastedInvite = try! NSRegularExpression(
        pattern: #"(?<![\w.-])(?:https?://)?(?:www\.)?((?:discord\.gg|discord(?:app)?\.com/invite|chat\.whatsapp\.com)/[A-Za-z0-9_-]+)"#,
        options: .caseInsensitive
    )

    /// The text with "https://" and "www." dropped from each Discord or WhatsApp invite, so it saves.
    static func normalized(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return pastedInvite.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
    }

    /// The first Discord or WhatsApp invite in the text, as a link to open.
    static func firstInvite(in text: String) -> (url: URL, app: App)? {
        let text = normalized(text)
        guard let match = invite.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let hostRange = Range(match.range(at: 1), in: text),
              let codeRange = Range(match.range(at: 2), in: text)
        else { return nil }
        let host = text[hostRange].lowercased()
        guard let url = URL(string: "https://\(host)/\(text[codeRange])") else { return nil }
        return (url, host.contains("whatsapp") ? .whatsApp : .discord)
    }
}
