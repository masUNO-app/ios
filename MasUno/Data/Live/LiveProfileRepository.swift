import Foundation
import Supabase

/// The live `ProfileRepository` (B7): your row in `my_profile`, edited through `complete_profile`, plus
/// `my_invites` and `mark_beta_tester` (N37).
final class LiveProfileRepository: ProfileRepository {
    private let client: SupabaseClient
    private let activities: ActivityCatalog

    init(client: SupabaseClient, activities: ActivityCatalog) {
        self.client = client
        self.activities = activities
    }

    func fetchMyProfile() async throws -> Profile? {
        try await profile {
            try await client.from("my_profile").select().execute().value
        }
    }

    /// `complete_profile` updates an existing profile and never changes its campus (`docs/API.md`).
    func updateProfile(_ input: ProfileInput) async throws -> Profile {
        let updated = try await profile {
            try await client.rpc("complete_profile", params: CompleteProfileParams(input)).execute().value
        }
        guard let updated else { throw DomainError.notAuthenticated }
        return updated
    }

    func fetchInvites() async throws -> [Invite] {
        try await liveRequest {
            let rows: [InviteRow] = try await client.rpc("my_invites").execute().value
            return rows.map(\.invite)
        }
    }

    func markBetaTester() async throws -> Profile {
        let updated = try await profile {
            try await client.rpc("mark_beta_tester").execute().value
        }
        guard let updated else { throw DomainError.notAuthenticated }
        return updated
    }

    func setFlair(_ flair: String?) async throws -> String? {
        try await liveRequest {
            try await client.rpc("set_flair", params: SetFlairParams(flair: flair)).execute().value
        }
    }

    func setActivitySharing(_ on: Bool) async throws -> Bool {
        try await liveRequest {
            try await client.rpc("set_activity_sharing", params: SetActivitySharingParams(on: on)).execute().value
        }
    }

    func touchPresence() async throws {
        try await liveRequest {
            _ = try await client.rpc("touch_presence").execute()
        }
    }

    private func profile(_ query: () async throws -> [MyProfileRow]) async throws -> Profile? {
        try await liveRequest {
            guard let row = try await query().first else { return nil }
            await activities.loadIfNeeded()
            return row.profile(activity: activities.activity(slug:))
        }
    }
}
