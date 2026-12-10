import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §2

// MARK: - 会话（GET /auth/me、登录、注册、加入 的响应）

struct SessionUser: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let username: String
    let nickname: String
    let admin: Bool
}

struct Member: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let username: String
    let nickname: String
}

struct Family: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let ownerId: Int
    let members: [Member]
    /// 新家庭（上手引导）：服务端判定 fresh = true
    var fresh: Bool?
}

struct Session: Codable, Hashable, Sendable {
    let user: SessionUser
    let family: Family
}

// MARK: - 请求体

struct LoginRequest: Encodable, Hashable, Sendable {
    var username: String
    var password: String
    /// "MOBILE" / "PC"；同类型设备会话互斥
    var device: String
}

struct RegisterRequest: Encodable, Hashable, Sendable {
    var username: String
    var nickname: String
    var password: String
    var familyName: String?
    var inviteCode: String?
    var device: String
}

struct JoinRequest: Encodable, Hashable, Sendable {
    var username: String
    var nickname: String
    var password: String
    var device: String
}

struct JoinExistingRequest: Encodable, Hashable, Sendable {
    var device: String
}

struct ProfileUpdateRequest: Encodable, Hashable, Sendable {
    var nickname: String
}

struct PasswordChangeRequest: Encodable, Hashable, Sendable {
    var currentPassword: String
    var newPassword: String
}

struct FamilyRenameRequest: Encodable, Hashable, Sendable {
    var name: String
}

// MARK: - 邀请

struct InvitationPreview: Codable, Hashable, Sendable {
    let familyName: String
    let inviterNickname: String
    let expiresAt: Date
}

struct CreatedInvitation: Codable, Hashable, Sendable {
    let url: String
    let expiresAt: Date
}

// MARK: - 通行密钥 / API Token

struct PasskeyCredential: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String?
    let backedUp: Bool
    let transports: String?
    let createdAt: Date
    let lastUsedAt: Date?
}

struct TokenRow: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let tokenPrefix: String
    let createdAt: Date
    let lastUsedAt: Date?
}

struct TokenCreation: Codable, Hashable, Sendable {
    let token: String
}
