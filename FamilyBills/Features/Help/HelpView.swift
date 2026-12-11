import SwiftUI

// 任务 A7 · 使用帮助（移植 Web 端 views/HelpView.vue，文案逐字保留）
// 原生适配：删去「装到主屏幕，开启提醒」一节；「三步上手」去掉键盘快捷键（改为悬浮「＋」）；
// 「功能在哪里」去掉 "/" 聚焦快捷键；「截图识别」改为原生三入口（相册 / 拍照 / 粘贴）；
// 新增「Face ID 解锁」一节。未登录时由 AuthFlowView 以 Sheet 呈现，登录后是 Route.help。

@MainActor struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                MonthMenuExperimentView()
                stepsCard
                payerCard
                whereCard
                screenshotCard
                shortcutCard
                statementCard
                chatCard
                numbersCard
                faceIDCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .navigationTitle(Route.help.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 【临时实验 UI-03，定因后删除】工具栏右上角并排放三种写法，看哪种能显示文字
            ToolbarItem(placement: .topBarTrailing) {
                Menu { Text("占位") } label: { Text("12月") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu { Text("占位") } label: { Text("12月") }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Picker("月", selection: .constant(12)) {
                    Text("12月").tag(12)
                }
                .pickerStyle(.menu)
            }
        }
    }

    // MARK: - 文本助手

    private func heading(_ text: String) -> Text {
        Text(text).fontWeight(.semibold).foregroundColor(Theme.textHeading)
    }

    private func bodyText(_ text: Text) -> some View {
        text
            .font(.subheadline)
            .foregroundColor(Theme.textSecondary)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func tipText(_ text: Text) -> some View {
        text
            .font(.footnote)
            .foregroundColor(Theme.textMuted)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stepRow(_ index: Int, _ text: Text) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(String(index) + ".")
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
            text
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bulletRow(_ text: Text) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("·")
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
            text
                .font(.subheadline)
                .foregroundColor(Theme.textSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 三步上手

    private var stepsCard: some View {
        PanelCard(title: "三步上手", systemImage: "book", content: {
                VStack(alignment: .leading, spacing: 9) {
                    stepRow(1, heading("记一笔") + Text("：点右下角悬浮「＋」，填金额、选分类即可保存；付款人可改选对方，帮对方垫付的账一目了然；截图可点「识别截图」自动填表。"))
                    stepRow(2, heading("请家人加入") + Text("：「我的 → 家庭成员与邀请」生成邀请链接，对方打开链接创建账号即可共用这本账；人数上限由管理员在「系统管理」中调整。"))
                    stepRow(3, heading("一起看结果") + Text("：统计页按月看分类排行（点任意分类可看全年走势、环比变化），年底有「年度报告」；资金账户余额和实际对不上时，用账户页的「对账」一键校准。"))
                }
        })
    }

    // MARK: - 「付款人」和「归属」是什么

    private var payerCard: some View {
        PanelCard(title: "「付款人」和「归属」是什么", systemImage: "person.2", content: {
                VStack(alignment: .leading, spacing: 9) {
                    bodyText(Text("付款人 = 这笔钱实际谁掏的；归属 = 这笔账算") + heading("家庭公共") + Text("，还是某个人自己的。"))
                    bodyText(Text("默认归属家庭公共，日常开销不用改；给个人的开支（比如一方的爱好）在记账详情里改成对应成员，统计页「钱为谁花」就会分开算。"))
                    tipText(heading("金色 / 玫色") + Text("首字标记代表两位成员（第一位金色、第二位玫色），全站一致。"))
                }
        })
    }

    // MARK: - 功能在哪里

    private var whereCard: some View {
        PanelCard(title: "功能在哪里", systemImage: "map", content: {
                VStack(alignment: .leading, spacing: 9) {
                    bulletRow(Text("待收回（报销、垫付结算）和回收站：「我的」页底部。"))
                    bulletRow(Text("分类 / 预算 / 周期账单 / 资金账户：「我的 → 记账设置」。"))
                    bulletRow(Text("找某一笔：账单页顶部搜索框直接搜备注；筛选按类型、分类、成员、日期。"))
                }
        })
    }

    // MARK: - 截图识别

    private var screenshotCard: some View {
        PanelCard(title: "截图识别", systemImage: "camera", content: {
                VStack(alignment: .leading, spacing: 9) {
                    bodyText(Text("点「记一笔」里的「识别截图」，可以从") + heading("相册") + Text("选择、直接") + heading("拍照")
                        + Text("，或") + heading("粘贴") + Text("剪贴板里的账单截图。"))
                    tipText(Text("识别结果先填入表单由你核对，再点保存；快捷指令全自动模式见下一条。"))
                }
        })
    }

    // MARK: - iOS 快捷指令

    private var shortcutCard: some View {
        PanelCard(title: "iOS 快捷指令：拍照自动记账", systemImage: "camera", content: {
                VStack(alignment: .leading, spacing: 9) {
                    stepRow(1, heading("生成 Token") + Text("：到「我的 → 修改密码与 API 令牌」生成一个 API Token。"))
                    stepRow(2, heading("配置快捷指令") + Text("：在 iPhone 的「快捷指令」App 里配置拍照识别。"))
                    stepRow(3, heading("拍照记账") + Text("：拍下小票即可自动入账，不用打开网页。"))
                    tipText(Text("识别结果会先给你确认再入账，不会静默记账。"))
                }
        })
    }

    // MARK: - 月度对账单

    private var statementCard: some View {
        PanelCard(title: "月度对账单：月底把账对清", systemImage: "doc.text", content: {
                VStack(alignment: .leading, spacing: 9) {
                    bodyText(Text("翻到账单页的上一个自然月，会出现「生成对账单」入口。对账单是当月账目的") + heading("快照")
                        + Text("：净支出、分类 TOP5、两人各自的收支、还挂着的待收回，一目了然。"))
                    bodyText(Text("两人各自点「确认无误」，全部确认后该月标记「已对清」；发现漏记点「重新对账」，快照按最新账目更新；有争议的账点「有疑问」写一句话，对方手机会收到提醒。"))
                    tipText(Text("每月 1 日自动生成上月的对账单并推送；年度报告页能看到全年 12 个月的对账状态。"))
                }
        })
    }

    // MARK: - 聊天快捷命令

    private var chatCard: some View {
        PanelCard(title: "聊天里的快捷命令", systemImage: "message", content: {
                VStack(alignment: .leading, spacing: 9) {
                    bodyText(Text("家庭聊天框直接发送这些命令，会立即回复统计摘要："))
                    bulletRow(heading("/本月") + Text(" · ") + heading("/上月") + Text(" — 当期支出 / 收入 / 结余和花钱最多的分类"))
                    bulletRow(heading("/预算") + Text(" — 本月预算用了多少、还剩多少"))
                    bulletRow(heading("/待收回") + Text(" — 还挂着的报销与代垫"))
                    tipText(Text("数字与统计页同源，月底对账前先发一条 /本月 心里有数。"))
                }
        })
    }

    // MARK: - 两个收支数字

    private var numbersCard: some View {
        PanelCard(title: "为什么两个收支数字不一样", systemImage: "building.columns", content: {
                bodyText(Text("统计页「净支出」按") + heading("消费口径") + Text("：退款会冲减原支出；顶部收支摘要按") + heading("资金流")
                    + Text("：钱实际进出多少算多少。两边不同是正常的——一个回答「实际花了多少」，一个回答「账户过了多少账」。统计页分类排行按消费口径（与预算、对账单一致）。"))
        })
    }

    // MARK: - Face ID 解锁（原生新增）

    private var faceIDCard: some View {
        PanelCard(title: "Face ID 解锁", systemImage: "faceid", content: {
                VStack(alignment: .leading, spacing: 9) {
                    bodyText(Text("在「我的 → 账号与安全」里开启应用锁后，每次回到 App 都需要验证面容 ID 或输入密码，账目只有你们能看。"))
                    tipText(Text("验证没有通过时，回到锁定页点「用面容 ID / 密码解锁」即可重试；关闭应用锁也在「账号与安全」里操作。"))
                }
        })
    }
}
