import Foundation
import Supabase

/// The live `SafetyRepository` (B7): the `report`, `report_message`, `block`, `unblock`, `my_blocks`
/// and `send_feedback` RPCs.
final class LiveSafetyRepository: SafetyRepository {
    private let client: SupabaseClient

    init(client: SupabaseClient) {
        self.client = client
    }

    func report(_ target: ReportTarget, reason: ReportReason, note: String?) async throws {
        try await liveRequest {
            let function = if case .message = target { "report_message" } else { "report" }
            _ = try await client.rpc(function, params: ReportParams(target: target, reason: reason, note: note)).execute()
        }
    }

    func block(userID: UUID) async throws {
        try await liveRequest {
            _ = try await client.rpc("block", params: UserIDParams(userID: userID)).execute()
        }
    }

    func unblock(userID: UUID) async throws {
        try await liveRequest {
            _ = try await client.rpc("unblock", params: UserIDParams(userID: userID)).execute()
        }
    }

    func sendFeedback(_ kind: FeedbackKind, message: String, appVersion: String?, device: String?) async throws {
        try await liveRequest {
            let params = FeedbackParams(kind: kind, message: message, appVersion: appVersion, device: device)
            _ = try await client.rpc("send_feedback", params: params).execute()
        }
    }

    func fetchBlockedPeople() async throws -> [PersonSummary] {
        try await liveRequest {
            let rows: [BlockedPersonRow] = try await client.rpc("my_blocks").execute().value
            return rows.map(\.person)
        }
    }
}
