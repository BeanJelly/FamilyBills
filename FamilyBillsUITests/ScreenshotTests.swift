import XCTest

/// 界面截图：按场景表逐个启动 App（带 -uitest 参数，用假数据、不连网络），
/// 把每一屏截图写到 SCREENSHOT_DIR（CI 通过 TEST_RUNNER_SCREENSHOT_DIR 传入主机目录）。
/// 同时把每张图挂成测试附件，万一文件没写出来还能从 xcresult 里导出。
///
/// 环境变量 SCREENSHOT_ONLY：只跑名字包含该子串的场景（CI 默认全跑）。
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

    private static var scenes: [Scene] {
        var list: [Scene] = [
            Scene(name: "tab-ledger", tab: "ledger", swipes: 2),
            Scene(name: "tab-statistics", tab: "statistics", swipes: 3),
            Scene(name: "tab-statistics-structure", tab: "statistics",
                  extraArgs: ["-uitest-stats-trend", "structure"]),
            Scene(name: "tab-statistics-year", tab: "statistics", swipes: 3,
                  extraArgs: ["-uitest-stats-mode", "year"]),
            Scene(name: "sheet-category-trend", tab: "statistics",
                  extraArgs: ["-uitest-stats-trend-sheet", "1"]),
            Scene(name: "tab-settings", tab: "settings", swipes: 1),
            Scene(name: "dark-tab-ledger", appearance: "dark", tab: "ledger"),
            Scene(name: "dark-tab-statistics", appearance: "dark", tab: "statistics", swipes: 1),
            Scene(name: "dark-tab-statistics-year", appearance: "dark", tab: "statistics", swipes: 2,
                  extraArgs: ["-uitest-stats-mode", "year"]),
            Scene(name: "dark-tab-settings", appearance: "dark", tab: "settings"),
        ]
        for route in routes {
            list.append(Scene(name: "route-" + route, tab: "settings", route: route, swipes: 1))
        }
        for route in ["budget", "weight", "accounts", "family"] {
            list.append(Scene(name: "dark-route-" + route, appearance: "dark", tab: "settings", route: route))
        }
        for sheet in ["editor", "editorTransfer", "entryDetail", "transfers", "statement", "chat"] {
            list.append(Scene(name: "sheet-" + sheet, tab: "ledger", sheet: sheet))
        }
        list.append(Scene(name: "dark-sheet-editor", appearance: "dark", tab: "ledger", sheet: "editor"))
        list.append(Scene(name: "dark-sheet-entryDetail", appearance: "dark", tab: "ledger", sheet: "entryDetail"))
        return list
    }

    @MainActor
    func testScreenshots() throws {
        let environment = ProcessInfo.processInfo.environment
        let directory = environment["SCREENSHOT_DIR"] ?? NSTemporaryDirectory() + "/screenshots"
        let only = environment["SCREENSHOT_ONLY"] ?? ""
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let scenes = Self.scenes.filter { only.isEmpty || $0.name.contains(only) }
        // 每个场景 1 张首屏 + swipes 张滑动截图：期望张数可以精确算出来，写少了一张就是失败
        let expected = scenes.reduce(0) { $0 + 1 + $1.swipes }
        var written = 0

        for scene in scenes {
            let app = XCUIApplication()
            app.launchArguments = scene.arguments
            app.launch()
            // 等首屏数据到位（假数据是同步回答的，主要是等动画和自动弹出的 Sheet）
            let hasSheet = scene.sheet != nil || scene.extraArgs.contains("-uitest-stats-trend-sheet")
            sleep(hasSheet ? 6 : 4)
            if shoot(scene.name, to: directory) { written += 1 }
            if scene.swipes > 0 {
                for index in 1...scene.swipes {
                    app.swipeUp()
                    sleep(1)
                    if shoot(scene.name + "-" + String(index), to: directory) { written += 1 }
                }
            }
            app.terminate()
        }
        XCTAssertGreaterThan(written, 0, "一张截图都没有写出来")
        XCTAssertEqual(written, expected, "应有 \(String(expected)) 张截图，实际写出 \(String(written)) 张")
    }

    @MainActor
    @discardableResult
    private func shoot(_ name: String, to directory: String) -> Bool {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return FileManager.default.createFile(atPath: directory + "/" + name + ".png", contents: png)
    }
}
