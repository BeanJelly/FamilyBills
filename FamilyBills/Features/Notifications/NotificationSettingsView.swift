import SwiftUI
import UIKit
import UserNotifications

// 通知与提醒设置页（docs/specs/ios-notifications-spec.md §4）
// 系统权限状态卡 + 每日习惯提醒（开关 + 时间）+ 财务与聊天提醒 + 测试与维护。
// 开关只改 AppSettings 并即时重排本地通知排期；系统授权状态只能由用户在系统设置里改，
// 这里提供「开启通知权限」（首次询问）与「前往系统设置」（已拒绝）两个入口。

@MainActor @Observable
final class NotificationSettingsModel {
    var isSendingTest = false
    var grantedTick = 0
    var deniedTick = 0

    /// 首次开启任一提醒开关时请求系统授权；被拒绝则回拨开关并提示
    func enableReminder(
        app: AppModel,
        revert: @MainActor () -> Void,
        onAuthorized: (@MainActor () async -> Void)? = nil
    ) async {
        let scheduler = app.notifications
        await scheduler.refreshStatus()
        if scheduler.authorizationStatus == .notDetermined {
            let granted = await scheduler.requestAuthorization()
            if granted {
                grantedTick += 1
            } else {
                deniedTick += 1
                app.toast.show("未获得通知权限，可到系统设置开启", style: .warning)
                revert()
                return
            }
        } else if !scheduler.isAuthorized {
            deniedTick += 1
            app.toast.show("通知权限已被关闭，请到系统设置开启", style: .warning)
            revert()
            return
        }
        if let onAuthorized {
            await onAuthorized()
        } else {
            await scheduler.syncDailyReminders(settings: app.settings)
        }
    }

    /// 权限卡上的主动授权按钮
    func requestAccess(app: AppModel) async {
        let scheduler = app.notifications
        let granted = await scheduler.requestAuthorization()
        if granted {
            grantedTick += 1
            app.toast.success("通知权限已开启")
            await app.syncNotifications(forceBills: true)
        } else {
            deniedTick += 1
        }
    }

    /// 发送一条 3 秒后到达的测试通知
    func sendTest(app: AppModel) async {
        guard !isSendingTest else { return }
        isSendingTest = true
        defer { isSendingTest = false }
        let scheduler = app.notifications
        await scheduler.refreshStatus()
        guard scheduler.isAuthorized else {
            app.toast.show("请先开启通知权限", style: .warning)
            return
        }
        let sent = await scheduler.sendTestNotification(privacyOn: app.settings.privacyOn)
        if sent {
            app.toast.success("测试通知已发出，稍后到达")
        } else {
            app.toast.show("测试通知发送失败", style: .warning)
        }
    }
}

@MainActor struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = NotificationSettingsModel()
    /// 拒权回滚守卫：由 revert() 造成的开关变化不再走一遍 onChange 的排期逻辑
    @State private var ledgerReminderReverting = false
    @State private var weightReminderReverting = false
    @State private var billReminderReverting = false
    @State private var budgetAlertReverting = false
    @State private var chatNotificationReverting = false

    var body: some View {
        @Bindable var settings = app.settings
        List {
            permissionSection
            Section {
                dailyReminderRow(
                    icon: "square.and.pencil",
                    title: "每日记账提醒",
                    isEnabled: $settings.dailyLedgerReminderEnabled,
                    minutes: $settings.dailyLedgerReminderMinutes)
                dailyReminderRow(
                    icon: "scalemass",
                    title: "每日体重提醒",
                    isEnabled: $settings.dailyWeightReminderEnabled,
                    minutes: $settings.dailyWeightReminderMinutes)
            } header: {
                Text("每日习惯")
            } footer: {
                Text("每天在设定时间提醒一次；首次打开开关时会请求通知权限。")
            }
            Section {
                toggleRow(icon: "repeat.circle", title: "到期账单提醒", isOn: $settings.billDueReminderEnabled)
                toggleRow(icon: "wallet.pass", title: "预算预警", isOn: $settings.budgetAlertEnabled)
                toggleRow(icon: "bubble.left.and.bubble.right", title: "家庭消息横幅", isOn: $settings.chatNotificationEnabled)
            } header: {
                Text("财务与聊天")
            } footer: {
                Text("到期账单在到期前 1 天上午 9 点提醒，覆盖周期账单、信用卡还款与待收回；预算用到八成与超支时各提醒一次。隐私模式开启时，通知里不显示金额与消息内容。")
            }
            Section {
                Button {
                    Task { await model.sendTest(app: app) }
                } label: {
                    HStack(spacing: 10) {
                        sectionIcon("paperplane")
                        if model.isSendingTest {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(model.isSendingTest ? "正在发送…" : "发送测试通知")
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 8)
                    }
                    .frame(minHeight: 44)
                }
                .disabled(model.isSendingTest)
            } header: {
                Text("测试")
            } footer: {
                Text("3 秒后送达一条「该记账啦」，可试用横幅、声音、长按操作按钮与点击跳转。远程推送（APNs）需要正式签名与后端支持，当前版本的通知全部在本机生成。")
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle("通知与提醒")
        .tint(Theme.primary)
        .task { await app.notifications.refreshStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // 从系统设置改完权限回来时刷新状态
                Task { await app.notifications.refreshStatus() }
            }
        }
        .sensoryFeedback(.success, trigger: model.grantedTick)
        .sensoryFeedback(.error, trigger: model.deniedTick)
        .onChange(of: settings.dailyLedgerReminderEnabled) { _, enabled in
            if ledgerReminderReverting {
                ledgerReminderReverting = false
                return
            }
            handleDailyToggle(enabled) {
                ledgerReminderReverting = true
                app.settings.dailyLedgerReminderEnabled = false
            }
        }
        .onChange(of: settings.dailyWeightReminderEnabled) { _, enabled in
            if weightReminderReverting {
                weightReminderReverting = false
                return
            }
            handleDailyToggle(enabled) {
                weightReminderReverting = true
                app.settings.dailyWeightReminderEnabled = false
            }
        }
        .onChange(of: settings.dailyLedgerReminderMinutes) { _, _ in
            Task { await app.notifications.syncDailyReminders(settings: app.settings) }
        }
        .onChange(of: settings.dailyWeightReminderMinutes) { _, _ in
            Task { await app.notifications.syncDailyReminders(settings: app.settings) }
        }
        .onChange(of: settings.billDueReminderEnabled) { _, enabled in
            if billReminderReverting {
                billReminderReverting = false
                return
            }
            if enabled {
                Task {
                    await model.enableReminder(
                        app: app,
                        revert: {
                            billReminderReverting = true
                            app.settings.billDueReminderEnabled = false
                        },
                        onAuthorized: {
                            await app.syncNotifications(forceBills: true)
                        }
                    )
                }
            } else {
                Task { await app.syncNotifications(forceBills: true) }
            }
        }
        .onChange(of: settings.budgetAlertEnabled) { _, enabled in
            if budgetAlertReverting {
                budgetAlertReverting = false
                return
            }
            if enabled {
                Task {
                    await model.enableReminder(
                        app: app,
                        revert: {
                            budgetAlertReverting = true
                            app.settings.budgetAlertEnabled = false
                        },
                        onAuthorized: {
                            await app.syncNotifications()
                        }
                    )
                }
            }
        }
        .onChange(of: settings.chatNotificationEnabled) { _, enabled in
            if chatNotificationReverting {
                chatNotificationReverting = false
                return
            }
            if enabled {
                Task {
                    await model.enableReminder(
                        app: app,
                        revert: {
                            chatNotificationReverting = true
                            app.settings.chatNotificationEnabled = false
                        },
                        onAuthorized: {}
                    )
                }
            }
        }
    }

    // MARK: - 权限卡

    private var permissionSection: some View {
        Section {
            HStack(spacing: 10) {
                sectionIcon("bell.badge")
                Text("系统通知权限")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                StatusChip(statusText, background: statusBackground, foreground: statusForeground)
            }
            .frame(minHeight: 44)
            HStack(spacing: 10) {
                sectionIcon("tray")
                Text("待触发提醒")
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                Text(String(app.notifications.pendingCount) + " 条")
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            }
            .frame(minHeight: 44)
            if app.notifications.authorizationStatus == .notDetermined {
                Button {
                    Task { await model.requestAccess(app: app) }
                } label: {
                    Text("开启通知权限")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
            } else if app.notifications.authorizationStatus == .denied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    Text("前往系统设置开启")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        } header: {
            Text("权限")
        } footer: {
            Text("提醒通过系统通知送达，权限随时可以在系统设置里修改。")
        }
    }

    private var statusText: String {
        switch app.notifications.authorizationStatus {
        case .notDetermined: return "未询问"
        case .denied: return "已拒绝"
        case .authorized: return "已允许"
        case .provisional: return "临时允许"
        case .ephemeral: return "临时会话"
        @unknown default: return "未知"
        }
    }

    private var statusBackground: Color {
        switch app.notifications.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return Theme.primarySoft
        case .denied: return Theme.dangerBackground
        default: return Theme.subtleBackground
        }
    }

    private var statusForeground: Color {
        switch app.notifications.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return Theme.primary
        case .denied: return Theme.danger
        default: return Theme.textSecondary
        }
    }

    // MARK: - 行构造

    private func dailyReminderRow(icon: String, title: String,
                                  isEnabled: Binding<Bool>, minutes: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                sectionIcon(icon)
                Toggle(title, isOn: isEnabled)
            }
            if isEnabled.wrappedValue {
                HStack(spacing: 10) {
                    sectionIcon("clock")
                    DatePicker("提醒时间", selection: timeBinding(minutes),
                               displayedComponents: .hourAndMinute)
                        .monospacedDigit()
                }
                .padding(.leading, 34)
            }
        }
        .padding(.vertical, 2)
        .animation(.snappy, value: isEnabled.wrappedValue)
    }

    private func toggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            sectionIcon(icon)
            Toggle(title, isOn: isOn)
        }
        .frame(minHeight: 44)
    }

    private func sectionIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 24)
            .accessibilityHidden(true)
    }

    /// 分钟数（距 0 点）↔ Date 双向绑定（DatePicker 只认 Date）
    private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                let time = NotificationPayloadBuilder.minutesToHourMinute(minutes.wrappedValue)
                return Calendar.current.date(
                    bySettingHour: time.hour, minute: time.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private func handleDailyToggle(_ enabled: Bool, revert: @escaping @MainActor () -> Void) {
        if enabled {
            Task { await model.enableReminder(app: app, revert: revert) }
        } else {
            Task { await app.notifications.syncDailyReminders(settings: app.settings) }
        }
    }
}
