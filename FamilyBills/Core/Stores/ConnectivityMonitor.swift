import Foundation
import Network

/// 网络可达性（NWPathMonitor）；回调切回主线程发布 isOnline。
/// start() 启动一次（重复调用无副作用）；stop() 取消后可再次 start()（重建监视器）。
@MainActor
@Observable
final class ConnectivityMonitor {
    private(set) var isOnline = true

    @ObservationIgnored private var monitor: NWPathMonitor?

    init() {}

    func start() {
        guard monitor == nil else { return }
        let newMonitor = NWPathMonitor()
        newMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                // NWPathMonitor 会用相同状态反复回调：值没变不发布，避免下游
                // RootView.onChange(of: isOnline) 误触发离线队列重放
                guard let self, self.isOnline != online else { return }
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
