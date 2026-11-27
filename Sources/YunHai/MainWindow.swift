import SwiftUI
import AppKit

/// 主窗口尺寸：每次启动都是窄版 560 宽，可在 560–680 之间调整
enum MainWindow {
    static let width: CGFloat = 560
    static let height: CGFloat = 620
    static let minWidth: CGFloat = 560
    static let maxWidth: CGFloat = 680
}

/// 拿到主窗口的 NSWindow：关闭尺寸自动保存，并把窗口设成 560×620（每次启动执行一次）
struct MainWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ConfiguratorView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ConfiguratorView: NSView {
        private var configured = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !configured else { return }
            configured = true
            window.setFrameAutosaveName("")
            // 等 SwiftUI 完成自己的窗口布局后再设尺寸
            DispatchQueue.main.async {
                var frame = window.frame
                let top = frame.maxY
                frame.size = window.frameRect(forContentRect: NSRect(x: 0, y: 0,
                                                                     width: MainWindow.width,
                                                                     height: MainWindow.height)).size
                frame.origin.y = top - frame.height
                window.setFrame(frame, display: true)
                window.center()
            }
        }
    }
}
