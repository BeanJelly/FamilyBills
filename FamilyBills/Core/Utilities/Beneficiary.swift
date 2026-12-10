import Foundation

struct BeneficiaryOption: Hashable, Sendable, Identifiable {
    let key: String
    let label: String
    var id: String { key }
}

/// 归属色调
enum BeneficiaryTone: Hashable, Sendable { case home, child, owner, partner }

/// 记账/筛选用归属：家庭公共（默认）+ 各成员 + 孩子
enum Beneficiary {
    /// 家庭公共 + 各成员 + 孩子
    static func options(_ members: [Member]) -> [BeneficiaryOption] {
        var result = [BeneficiaryOption(key: APIConstants.beneficiaryHome, label: "家庭公共")]
        for member in members {
            result.append(BeneficiaryOption(key: APIConstants.beneficiaryMemberPrefix + String(member.id),
                                            label: member.nickname))
        }
        result.append(BeneficiaryOption(key: APIConstants.beneficiaryChild, label: "孩子"))
        return result
    }

    /// key → 展示名（空 / "HOME" → "家庭公共"；"CHILD" → "孩子"；"M:<id>" → 昵称，找不到 → "家庭公共"）
    static func label(_ key: String?, members: [Member]) -> String {
        guard let key, !key.isEmpty, key != APIConstants.beneficiaryHome else { return "家庭公共" }
        if key == APIConstants.beneficiaryChild { return "孩子" }
        if let member = members.first(where: { APIConstants.beneficiaryMemberPrefix + String($0.id) == key }) {
            return member.nickname
        }
        return "家庭公共"
    }

    /// 公共 = 主色；成员按在 members 中的下标：0 → owner（金），其余 → partner（玫）；孩子 = child
    static func tone(_ key: String?, members: [Member]) -> BeneficiaryTone {
        guard let key, !key.isEmpty else { return .home }
        if key == APIConstants.beneficiaryHome { return .home }
        if key == APIConstants.beneficiaryChild { return .child }
        if let index = members.firstIndex(where: { APIConstants.beneficiaryMemberPrefix + String($0.id) == key }) {
            return index == 0 ? .owner : .partner
        }
        return .home
    }
}
