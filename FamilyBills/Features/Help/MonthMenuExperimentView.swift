import SwiftUI

// 【临时实验 UI-03，定因后删除】月份菜单各种写法的对照实验，只放在使用帮助页顶部。
@MainActor struct MonthMenuExperimentView: View {
    @State private var month = "2026-12"
    @State private var number = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("实验 1：Menu，标签不加修饰").font(.caption)
            Menu { Text("占位") } label: { Text("12月") }
            Text("实验 2：Menu + menuStyle(.button)").font(.caption)
            Menu { Text("占位") } label: { Text("12月") }.menuStyle(.button)
            Text("实验 3：Menu + menuStyle(.button) + buttonStyle(.plain)").font(.caption)
            Menu { Text("占位") } label: { Text("12月") }.menuStyle(.button).buttonStyle(.plain)
            Text("实验 4：实验 3 + foregroundColor").font(.caption)
            Menu { Text("占位") } label: { Text("12月").foregroundColor(Theme.text) }
                .menuStyle(.button).buttonStyle(.plain)
            Text("实验 5：Picker 菜单样式").font(.caption)
            Picker("月", selection: $number) {
                ForEach(1...12, id: \.self) { value in
                    Text("\(String(value))月").tag(value)
                }
            }
            .pickerStyle(.menu)
            Text("实验 6：MonthPicker 原样放在页面内").font(.caption)
            MonthPicker(month: $month)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}
