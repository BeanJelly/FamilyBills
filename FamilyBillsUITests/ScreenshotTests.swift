import XCTest

/// 界面截图：按场景表逐个启动 App（带 -uitest 参数，用假数据、不连网络），
/// 把每一屏截图写到 SCREENSHOT_DIR（CI 通过 TEST_RUNNER_SCREENSHOT_DIR 传入主机目录）。
/// 同时把每张图挂成测试附件，万一文件没写出来还能从 xcresult 里导出。
///
/// 场景按类别分成几个测试方法：XCUITest 的 `launch()` 一失败（模拟器偶发卡住，等 180 秒后报
/// 「Application … does not have a process ID」），所在的测试方法就地中止。分组之后只丢这一组，
/// CI 再用 `xcodebuild test -retry-tests-on-failure` 只重跑失败的这个方法。
/// （2026-12-21：原来所有场景在一个方法里，体重页那一次启动失败，后面的 24 张全没了。）
///
/// 环境变量 SCREENSHOT_ONLY：只跑名字包含该子串的场景（CI 默认全跑）。
/// 环境变量 SCREENSHOT_SMALL=1：只在这个标记下才跑小屏场景（testSmallScreenScreenshots）——工作流在另一台
/// 更窄的模拟器上单独调这个方法，主机型的全量轮里它什么都不做。超大字号的场景（ax-*）用 UIKit 的启动参数
/// `-UIPreferredContentSizeCategoryName` 只作用于自己那一次启动，不影响同一台模拟器上的其它场景。
final class ScreenshotTests: XCTestCase {
    struct Scene {
        let name: String
        var appearance: String = "light"
        var tab: String?
        var route: String?
        var sheet: String?
        /// 截完首屏后再向上滑几次（每滑一次截一张）
        var swipes: Int = 0
        /// 附加启动参数（例如统计页切换结构 / 按年 / 分类走势抽屉）
        var extraArgs: [String] = []

        var arguments: [String] {
            var args = ["-uitest", "-uitest-appearance", appearance]
            if let tab { args += ["-uitest-tab", tab] }
            if let route { args += ["-uitest-route", route] }
            if let sheet { args += ["-uitest-sheet", sheet] }
            args += extraArgs
            return args
        }
    }

    private static let routes = [
        "review", "report", "netWorth", "family", "categories", "tags", "budget", "subscriptions", "recurring",
        "accounts", "goals", "receivables", "trash", "importCSV", "weight", "security", "notifications",
        "system", "help", "accountFlow",
    ]

    /// 三个 Tab、统计页的几种形态和分类走势抽屉
    private static let tabScenes: [Scene] = [
        Scene(name: "tab-ledger", tab: "ledger", swipes: 2),
        Scene(name: "tab-statistics", tab: "statistics", swipes: 3),
        Scene(name: "tab-statistics-structure", tab: "statistics",
              extraArgs: ["-uitest-stats-trend", "structure"]),
        Scene(name: "tab-statistics-year", tab: "statistics", swipes: 3,
              extraArgs: ["-uitest-stats-mode", "year"]),
        Scene(name: "tab-statistics-custom", tab: "statistics", swipes: 2,
              extraArgs: ["-uitest-stats-mode", "custom"]),
        Scene(name: "sheet-category-trend", tab: "statistics",
              extraArgs: ["-uitest-stats-trend-sheet", "1"]),
        Scene(name: "tab-settings", tab: "settings", swipes: 1),
    ]

    /// 二级页（每个页面首屏 + 滑动一屏），按路由表对半分成两组
    private static let routeScenesFirstHalf: [Scene] = routes[0 ..< 10].map {
        Scene(name: "route-" + $0, tab: "settings", route: $0, swipes: 1)
    }
    private static let routeScenesSecondHalf: [Scene] = routes[10...].map {
        Scene(name: "route-" + $0, tab: "settings", route: $0, swipes: 1)
    }

    /// 弹层
    private static let sheetScenes: [Scene] = ["editor", "editorTransfer", "entryDetail", "transfers", "statement", "chat"].map {
        Scene(name: "sheet-" + $0, tab: "ledger", sheet: $0)
    } + [
        Scene(name: "dark-sheet-editor", appearance: "dark", tab: "ledger", sheet: "editor"),
        Scene(name: "dark-sheet-entryDetail", appearance: "dark", tab: "ledger", sheet: "entryDetail"),
    ]

    /// 深色外观
    private static let darkScenes: [Scene] = [
        Scene(name: "dark-tab-ledger", appearance: "dark", tab: "ledger"),
        Scene(name: "dark-tab-statistics", appearance: "dark", tab: "statistics", swipes: 1),
        Scene(name: "dark-tab-statistics-year", appearance: "dark", tab: "statistics", swipes: 2,
              extraArgs: ["-uitest-stats-mode", "year"]),
        Scene(name: "dark-tab-settings", appearance: "dark", tab: "settings"),
    ] + ["budget", "weight", "accounts", "family"].map {
        Scene(name: "dark-route-" + $0, appearance: "dark", tab: "settings", route: $0)
    }

    /// 超大字号：辅助功能字号里最大的一档 AX5（UICTContentSizeCategoryAccessibilityXXXL；AccessibilityM / L / XL /
    /// XXL / XXXL 对应 AX1–AX5）。只给需要的场景指定（见 largeTextScenes），同一台模拟器上的其它场景不受影响
    private static let largeTextArgs = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]

    /// 超大字号下的三个页面：分类管理页（格子换成流式布局后，要看大字号下排不排得开）、同批改过的预算页和
    /// 系统管理页。2026-12-24 加：在此之前所有截图都是常规字号，大字号下的排布没人看过
    private static let largeTextScenes: [Scene] = [
        Scene(name: "ax-route-categories", tab: "settings", route: "categories", swipes: 2, extraArgs: largeTextArgs),
        Scene(name: "ax-route-budget", tab: "settings", route: "budget", extraArgs: largeTextArgs),
        Scene(name: "ax-route-system", tab: "settings", route: "system", extraArgs: largeTextArgs),
    ]

    /// 小屏机型：同样三个页面，再加「小屏 + 超大字号」叠在一起的分类管理页。工作流在另一台更窄的模拟器上
    /// 单独跑 testSmallScreenScreenshots（带环境变量 SCREENSHOT_SMALL=1）；主机型的全量轮里那个方法什么都不做
    private static let smallScenes: [Scene] = [
        Scene(name: "small-route-categories", tab: "settings", route: "categories", swipes: 1),
        Scene(name: "small-route-budget", tab: "settings", route: "budget"),
        Scene(name: "small-route-system", tab: "settings", route: "system"),
        Scene(name: "small-ax-route-categories", tab: "settings", route: "categories", swipes: 2, extraArgs: largeTextArgs),
    ]

    @MainActor func testTabScreenshots() throws { try shootScenes(Self.tabScenes) }
    @MainActor func testRouteScreenshotsFirstHalf() throws { try shootScenes(Self.routeScenesFirstHalf) }
    @MainActor func testRouteScreenshotsSecondHalf() throws { try shootScenes(Self.routeScenesSecondHalf) }
    @MainActor func testSheetScreenshots() throws { try shootScenes(Self.sheetScenes) }
    @MainActor func testDarkScreenshots() throws { try shootScenes(Self.darkScenes) }
    @MainActor func testLargeTextScreenshots() throws { try shootScenes(Self.largeTextScenes) }

    @MainActor func testSmallScreenScreenshots() throws {
        // 只在「小屏」那一轮跑（TEST_RUNNER_SCREENSHOT_SMALL=1）；主机型的全量轮里直接返回
        guard ProcessInfo.processInfo.environment["SCREENSHOT_SMALL"] == "1" else { return }
        // 先空跑一次（预热）：这一轮跑在刚启动的第二台模拟器上，App 的第一次启动是冷启动，跳到指定页面比平时慢。
        // 不预热的话第一个场景会拍在账单页的加载占位图上（2026-12-24 运行 #87）。这一轮带失败重试，
        // 预热这次启动要是失败（超时），重试时模拟器已经是热的
        let warmUp = XCUIApplication()
        warmUp.launchArguments = Self.smallScenes[0].arguments
        warmUp.launch()
        sleep(5)
        warmUp.terminate()
        sleep(1)
        try shootScenes(Self.smallScenes)
    }

    @MainActor private func shootScenes(_ scenes: [Scene]) throws {
        let environment = ProcessInfo.processInfo.environment
        let directoryURL = URL(fileURLWithPath: environment["SCREENSHOT_DIR"]
            ?? NSTemporaryDirectory() + "/screenshots", isDirectory: true)
        let only = environment["SCREENSHOT_ONLY"] ?? ""
        let selected = scenes.filter { only.isEmpty || $0.name.contains(only) }
        guard !selected.isEmpty else { return }
        try FileManager.default.createDirectory(atPath: directoryURL.path, withIntermediateDirectories: true)
        // 每个场景 1 张首屏 + swipes 张滑动截图：期望张数可以精确算出来，写少了一张就是失败
        let expected = selected.reduce(0) { $0 + 1 + $1.swipes }
        var written = 0
        // 失败明细按场景名记下来，最后一个断言一次性报出，日志里能直接定位是哪个场景坏了
        var foregroundFailures: [String] = []
        var fixtureMisses: [String] = []

        for scene in selected {
            let app = XCUIApplication()
            app.launchArguments = scene.arguments
            app.launch()
            // 等启动进入前台（假数据是同步回答的，主要是等动画和自动弹出的 Sheet）：
            // wait(for:timeout:) 只盯进程状态，不去反复抓整棵无障碍树；
            // 等待有 30 秒上限，超时再给一次 10 秒的短机会
            let hasSheet = scene.sheet != nil || scene.extraArgs.contains("-uitest-stats-trend-sheet")
            let inForeground = app.wait(for: .runningForeground, timeout: 30)
                || app.wait(for: .runningForeground, timeout: 10)
            guard inForeground && app.state == .runningForeground else {
                foregroundFailures.append(scene.name)
                XCTFail("场景 " + scene.name + " 启动后没有进入前台（state=\(String(describing: app.state))，"
                    + "多半是模拟器偶发卡住；其它场景继续）")
                app.terminate()
                sleep(1)
                continue
            }
            // 先等转场 / 弹层动画彻底稳定，再做一次存在性快查：
            // waitForExistence 在元素不存在时会抓整棵无障碍树（日志里的 Capturing element
            // debug description），每个场景都白等几秒，sheet 场景还会卡死超时
            sleep(hasSheet ? 4 : 2)
            // 假数据缺这条路由时接口回 404，App 把「截图假数据没有这个接口：…」渲染成错误文案：
            // 截图照样截（人要看坏在哪），但场景名记进失败汇总，任务不再静默带病通过
            let missingFixture = app.staticTexts.containing(
                NSPredicate(format: "label CONTAINS %@", "截图假数据没有这个接口")).firstMatch
            if missingFixture.exists {
                fixtureMisses.append(scene.name)
            }
            if shoot(scene.name, to: directoryURL) { written += 1 }
            if scene.swipes > 0 {
                for index in 1...scene.swipes {
                    app.swipeUp()
                    sleep(1)
                    if shoot(scene.name + "-" + String(index), to: directoryURL) { written += 1 }
                }
            }
            app.terminate()
            // 让模拟器把上一个进程收干净再启动下一个，减少偶发的启动卡住
            sleep(1)
        }
        XCTAssertGreaterThan(written, 0, "一张截图都没有写出来")
        XCTAssertEqual(written, expected, "应有 \(String(expected)) 张截图，实际写出 \(String(written)) 张")
        XCTAssertTrue(foregroundFailures.isEmpty,
                      "以下场景没有进入前台：" + foregroundFailures.joined(separator: ", "))
        XCTAssertTrue(fixtureMisses.isEmpty,
                      "以下场景的界面出现了「缺假数据」的 404 错误文案（去 tools/gen_uitest_fixtures.py 补路由）："
                      + fixtureMisses.joined(separator: ", "))
    }

    @MainActor
    @discardableResult
    private func shoot(_ name: String, to directory: URL) -> Bool {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let fileURL = directory.appendingPathComponent(name + ".png")
        do {
            try png.write(to: fileURL)
            return true
        } catch {
            XCTFail("截图 " + name + " 写入失败（" + String(describing: error) + "）")
            return false
        }
    }
}
