import Foundation

/// 统一错误。status == 0 表示网络层错误 / 取消。
struct APIError: Error, Sendable, Hashable {
    let status: Int
    /// NETWORK_ERROR / CANCELLED 或服务端返回的 code
    let code: String
    let message: String
    /// DUPLICATE_SUSPECTED 时附带的相似账目
    let existing: [Entry]?

    var isNetworkError: Bool { status == 0 && code == "NETWORK_ERROR" }
    /// 取消只可能来自网络层（status == 0）；服务端永远不会返回 CANCELLED 码
    var isCancelled: Bool { status == 0 && code == "CANCELLED" }
    var isUnauthorized: Bool { status == 401 }

    static func network(writing: Bool) -> APIError {
        APIError(
            status: 0,
            code: "NETWORK_ERROR",
            message: writing
                ? "暂时无法连接。填写内容已保留；请重试，或刷新账单确认是否已经保存。"
                : "暂时无法连接到账本，请检查网络后重试。",
            existing: nil
        )
    }

    /// 证书 / ATS / 地址格式等非离线类网络错误（code 非 NETWORK_ERROR，不触发离线队列暂存）
    static func fatalNetwork(code: String, message: String) -> APIError {
        APIError(status: 0, code: code, message: message, existing: nil)
    }

    static func cancelled() -> APIError {
        APIError(status: 0, code: "CANCELLED", message: "请求已取消", existing: nil)
    }

    /// 把任意错误转成可展示文案（兼容 APIError 与 LocalizedError）
    static func message(_ error: any Error) -> String {
        if let apiError = error as? APIError {
            return apiError.message
        }
        if let localized = error as? any LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        return "操作失败，请稍后重试"
    }
}
