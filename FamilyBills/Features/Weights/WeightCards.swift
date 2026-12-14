import SwiftUI
import UIKit

// MARK: - 记录卡（独立子视图：按键只重算自己）

@MainActor
struct WeightRecordCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app

    /// 记录日期下限 1900-01-01：只解析一次
    private static let minRecordDate = LedgerDate.parse("1900-01-01") ?? Date.distantPast

    /// 记录日期可选范围：1900-01-01 … 今天（每次渲染动态解析今天，
    /// 跨午夜驻留页面后仍能选到当天；max 保证时钟漂移时 lower <= upper 不崩溃）
    private var recordDateRange: ClosedRange<Date> {
        let today = LedgerDate.parse(LedgerDate.today()) ?? Date()
        return Self.minRecordDate ... max(Self.minRecordDate, today)
    }

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 10) {
                AmountField("体重（kg）", text: Binding(
                    get: { model.weightDraft },
                    set: { model.weightDraft = String($0.prefix(11)) }
                ), placeholder: "如 75.2")
                DateField("记录日期", date: Binding(
                    get: { model.recordDate },
                    set: { model.recordDate = $0 }
                ), in: recordDateRange)
                if let suggestion = model.healthSuggestion {
                    healthSuggestionPill(suggestion)
                }
                Button {
                    Task { await model.record(app) }
                } label: {
                    HStack(spacing: 8) {
                        if model.isSaving {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Theme.onPrimary)
                        }
                        Text("记下")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.onPrimary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .disabled(model.isSaving || model.weightDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("重记同一天直接覆盖；改日期可补记历史")
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    /// 健康今日体重一键填入胶囊（体重数值随隐私模式打码）
    private func healthSuggestionPill(_ suggestion: HealthWeightSample) -> some View {
        Button {
            model.weightDraft = Money.compact(suggestion.weightKg)
            model.healthSuggestion = nil
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.primary)
                Text("Apple 健康今日 " + Money.compact(suggestion.weightKg) + " kg · 填入")
                    .privacyRedacted()
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Theme.primarySoft))
            // 胶囊外观不变，命中区扩到 44pt
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 身体档案卡（独立子视图：档案表单按键只重算自己）

@MainActor
struct WeightProfileCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var myID: Int {
        app.session.user?.id ?? 0
    }

    private var myProfile: BodyProfile? {
        model.profiles.first(where: { $0.memberId == myID })
    }

    var body: some View {
        PanelCard {
            DisclosureGroup(isExpanded: Binding(
                get: { model.profileOpen },
                set: {
                    model.profileOpen = $0
                    model.profileTouched = true
                }
            )) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("体脂率按身高·性别·年龄估算（Deurenberg 公式），每次记体重自动计算")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    profileFields
                    if !model.profileError.isEmpty {
                        Text(model.profileError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("修改档案后，历史记录会按新档案重新计算体脂率。")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 10)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "ruler")
                        .font(.subheadline)
                        .foregroundStyle(Theme.primary)
                    Text("身体档案")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text(profileSummary)
                        .font(.caption)
                        .foregroundStyle(myProfile == nil ? Theme.primary : Theme.textMuted)
                        .lineLimit(1)
                }
            }
        }
    }

    private var profileSummary: String {
        if let profile = myProfile {
            return "\(String(profile.heightCm))cm · " + (profile.gender == "MALE" ? "男" : "女") + " · \(String(profile.age)) 岁"
        }
        return "去设置，解锁体脂率"
    }

    @ViewBuilder
    private var profileFields: some View {
        let heightField = VStack(alignment: .leading, spacing: 5) {
            Text("身高（cm）")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("178", text: Binding(
                get: { model.heightDraft },
                set: { model.heightDraft = String($0.prefix(3)) }
            ))
            .font(.body)
            .monospacedDigit()
            .keyboardType(.numberPad)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .accessibilityLabel("身高（厘米）")
        }
        let genderField = VStack(alignment: .leading, spacing: 5) {
            Text("性别")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Picker("性别", selection: Binding(
                get: { model.gender },
                set: { model.gender = $0 }
            )) {
                Text("男").tag("MALE")
                Text("女").tag("FEMALE")
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("性别")
        }
        let ageField = VStack(alignment: .leading, spacing: 5) {
            Text("年龄（岁）")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("34", text: Binding(
                get: { model.ageDraft },
                set: { model.ageDraft = String($0.prefix(3)) }
            ))
            .font(.body)
            .monospacedDigit()
            .keyboardType(.numberPad)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .accessibilityLabel("年龄（岁）")
        }
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                heightField
                ageField
                genderField
                saveProfileButton
            }
        } else {
            // 数值输入并排一行；性别整行分段控件，三个字段高度对齐不再参差
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    heightField
                    ageField
                }
                genderField
                saveProfileButton
            }
        }
    }

    private var saveProfileButton: some View {
        Button {
            Task { await model.saveProfile(app) }
        } label: {
            HStack(spacing: 8) {
                if model.isProfileSaving {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                }
                Text(myProfile == nil ? "保存" : "更新")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.onPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(model.isProfileSaving)
    }
}

// MARK: - Apple 健康同步卡（独立子视图：开关与导入按键只重算自己）

@MainActor
struct WeightHealthSyncCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        PanelCard(title: "Apple 健康", caption: "与「健康」App 互通体重", systemImage: "heart") {
            VStack(alignment: .leading, spacing: 10) {
                if HealthWeightService.isAvailable() {
                    Toggle("同步「健康」体重", isOn: Binding(
                        get: { app.settings.healthKitSyncEnabled },
                        set: { enabled in
                            Task { await model.setHealthSyncEnabled(enabled, app: app) }
                        }
                    ))
                    .disabled(model.isRequestingHealthAuth)
                    if app.settings.healthKitSyncEnabled {
                        Toggle("记体重时自动写入「健康」", isOn: Binding(
                            get: { app.settings.healthKitAutoWriteEnabled },
                            set: { model.setHealthAutoWriteEnabled($0, app: app) }
                        ))
                        syncButton
                        footerNotes
                    }
                } else {
                    Text("此设备无法使用 Apple 健康。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                }
                if !model.healthError.isEmpty {
                    Text(model.healthError)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.healthErrorKind == .permissionDenied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        } label: {
                            Label("前往系统设置", systemImage: "gearshape")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.refreshHealthPermissionStatus(app) }
            }
        }
    }

    private var syncButton: some View {
        Button {
            Task { await model.importFromHealth(app) }
        } label: {
            HStack(spacing: 8) {
                if model.isHealthSyncing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                }
                Text(syncButtonTitle)
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.onPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(model.isHealthSyncing)
    }

    private var syncButtonTitle: String {
        if model.isHealthSyncing, let progress = model.importProgress, progress.total > 0 {
            return "正在同步（\(String(progress.done))/\(String(progress.total))）"
        }
        return "从「健康」同步近 30 天"
    }

    private var footerNotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let last = app.settings.healthKitLastSyncAt {
                Text("上次同步：" + LedgerDate.shortStamp(last))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
            }
            Text("Apple 健康不向第三方公开读取授权状态；若未读到数据，请在「健康」App → 共享 → 小家账本 中开启读取权限。")
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
