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
    var isCancelled: Bool { code == "CANCELLED" }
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

    static func cancelled() -> APIError {
        APIError(status: 0, code: "CANCELLED", message: "请求已取消", existing: nil)
    }

    /// 把任意错误转成可展示文案
    static func message(_ error: any Error) -> String {
        (error as? APIError)?.message ?? "操作失败，请稍后重试"
    }
}
