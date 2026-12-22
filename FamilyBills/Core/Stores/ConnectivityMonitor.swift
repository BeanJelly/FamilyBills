import Foundation
import Network

/// 网络可达性（NWPathMonitor）；回调切回主线程发布 isOnline。
/// start() 启动一次（重复调用无副作用）；stop() 取消后可再次 start()（重建监视器）。
@MainActor
@Observable
final class ConnectivityMonitor {
    private(set) var isOnline = true

    @ObservationIgnored private var monitor: NWPathMonitor?
    /// 在途监视器的单调递增令牌：stop()/start() 换监视器后，旧监视器的迟到回调靠它丢弃
    /// （NWPathMonitor 的回调闭包捕获不到 MainActor，ObjectIdentifier 比较要跨线程读属性，
    /// 改成创建时就复制走的 Int 令牌更直接）
    @ObservationIgnored private var activeMonitorToken = 0
    @ObservationIgnored private var nextMonitorToken = 0

    init() {}

    isolated deinit {
        monitor?.cancel()
    }

    func start() {
        guard monitor == nil else { return }
        nextMonitorToken += 1
        let monitorToken = nextMonitorToken
        activeMonitorToken = monitorToken
        let newMonitor = NWPathMonitor()
        newMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                // NWPathMonitor 会用相同状态反复回调：值没变不发布，避免下游
                // RootView.onChange(of: isOnline) 误触发离线队列重放
                guard let self else { return }
                // 回调可能来自已被 stop()/start() 换掉或停掉的旧监视器：
                // 监视器已不在（stop 后）或令牌对不上（又被 start 换代）都不发布
                guard self.monitor != nil, self.activeMonitorToken == monitorToken else { return }
                guard self.isOnline != online else { return }
                self.isOnline = online
            }
        }
        newMonitor.start(queue: DispatchQueue(label: "FamilyBills.ConnectivityMonitor"))
        monitor = newMonitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }
}
