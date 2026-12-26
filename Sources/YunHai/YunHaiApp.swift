import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // 不使用系统记住的旧窗口尺寸：清掉所有保存的窗口位置/大小
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("NSWindow Frame") {
            defaults.removeObject(forKey: key)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
enum Main {
    @MainActor static func main() {
        if let t = SelfTest.arguments() { SelfTest.run(link: t.link, out: t.out, items: t.items) }
        YunHaiApp.main()
    }
}

struct YunHaiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    /// 主窗口标题：「云海去水印 v1.3.0」，版本号从 Info.plist 读取（没有时只显示名字）
    static var mainWindowTitle: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return version.isEmpty ? "云海去水印" : "云海去水印 v\(version)"
    }

    var body: some Scene {
        WindowGroup(Self.mainWindowTitle) {
            ContentView()
        }
        .defaultSize(width: MainWindow.width, height: MainWindow.height)
        .windowResizability(.contentSize)   // 按内容的最小/最大宽度（560–680）限制拉伸

        Settings {
            SettingsView()
        }
    }
}

