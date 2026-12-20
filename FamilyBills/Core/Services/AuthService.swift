import Foundation

/// 登录 / 注册 / 家庭与邀请 / 通行密钥（契约 01b §3.1）
@MainActor
final class AuthService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func login(_ input: LoginRequest) async throws -> Session {
        try await api.request(.post, "auth/login", body: try api.encode(input))
    }

    func register(_ input: RegisterRequest) async throws -> Session {
        try await api.request(.post, "auth/register", body: try api.encode(input))
    }

    func logout() async throws {
        try await api.requestEmpty(.post, "auth/logout")
    }

    func updateProfile(nickname: String) async throws -> Session {
        try await api.request(.patch, "auth/profile",
                              body: try api.encode(ProfileUpdateRequest(nickname: nickname)))
    }

    func changePassword(currentPassword: String, newPassword: String) async throws {
        try await api.requestEmpty(.put, "auth/password",
                                   body: try api.encode(PasswordChangeRequest(currentPassword: currentPassword,
                                                                              newPassword: newPassword)))
    }

    func invitationPreview(token: String) async throws -> InvitationPreview {
        let encoded = try APIClient.encodePathSegment(token)
        return try await api.request(.get, "invitations/\(encoded)")
    }

    func join(token: String, input: JoinRequest) async throws -> Session {
        let encoded = try APIClient.encodePathSegment(token)
        return try await api.request(.post, "invitations/\(encoded)", body: try api.encode(input))
    }

    func joinExisting(token: String, device: String) async throws -> Session {
        let encoded = try APIClient.encodePathSegment(token)
        return try await api.request(.post, "invitations/\(encoded)/join-existing",
                                     body: try api.encode(JoinExistingRequest(device: device)))
    }

    func createInvitation() async throws -> CreatedInvitation {
        try await api.request(.post, "family/invitations")
    }

    func renameFamily(name: String) async throws {
        try await api.requestEmpty(.patch, "family/name",
                                   body: try api.encode(FamilyRenameRequest(name: name)))
    }

    func listPasskeys() async throws -> [PasskeyCredential] {
        try await api.request(.get, "webauthn/credentials")
    }

    func deletePasskey(id: Int) async throws {
        try await api.requestEmpty(.delete, "webauthn/credentials/\(id)")
    }
}
