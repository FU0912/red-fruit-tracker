import AppIntents
import Foundation

@MainActor
enum ShortcutImportQueue {
    static let didChange = Notification.Name("RedFruitTracker.shortcutImportQueueDidChange")
    private static let key = "redFruitTracker.shortcutImportURLs"
    private static let pendingPasteKey = "redFruitTracker.shortcutPendingPaste"

    static func requestPaste() {
        UserDefaults.standard.set(true, forKey: pendingPasteKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func consumePasteRequest() -> Bool {
        guard UserDefaults.standard.bool(forKey: pendingPasteKey) else { return false }
        UserDefaults.standard.removeObject(forKey: pendingPasteKey)
        return true
    }

    static func enqueue(_ url: URL) {
        var values = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !values.contains(url.absoluteString) {
            values.append(url.absoluteString)
            UserDefaults.standard.set(values, forKey: key)
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func first() -> URL? {
        guard let value = UserDefaults.standard.stringArray(forKey: key)?.first else { return nil }
        return URL(string: value)
    }

    static func remove(_ url: URL) {
        let values = UserDefaults.standard.stringArray(forKey: key) ?? []
        UserDefaults.standard.set(values.filter { $0 != url.absoluteString }, forKey: key)
    }
}

struct ImportRedFruitFromClipboardIntent: AppIntent {
    static var title: LocalizedStringResource = "从剪贴板导入红果漫剧"
    static var description = IntentDescription("读取剪贴板中的红果分享链接并添加到书架。")
    static var openAppWhenRun = true

    @Parameter(title: "分享内容")
    var shareText: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let shareText else {
            ShortcutImportQueue.requestPaste()
            return .result(dialog: "正在从剪贴板导入红果作品。")
        }
        guard let url = ClipboardShareDetector.redFruitURL(in: shareText) else {
            return .result(dialog: "剪贴板里没有可识别的红果作品链接。")
        }

        ShortcutImportQueue.enqueue(url)
        return .result(dialog: "正在导入红果作品。")
    }
}

struct RedFruitTrackerAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ImportRedFruitFromClipboardIntent(),
            phrases: [
                "从剪贴板导入红果漫剧用\(.applicationName)",
                "使用\(.applicationName)导入剪贴板里的红果链接"
            ],
            shortTitle: "剪贴板导入",
            systemImageName: "doc.on.clipboard"
        )
    }
}
