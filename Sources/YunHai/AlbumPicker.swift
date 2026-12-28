import SwiftUI
import AppKit
import ImageIO

/// 图集缩略图：同时最多加载 4 张，缩小后只放在内存里
@MainActor
final class AlbumThumbnails: ObservableObject {
    @Published private(set) var images: [Int: CGImage] = [:]
    @Published private(set) var failed: Set<Int> = []

    private static let maxConcurrent = 4
    nonisolated private static let maxPixels = 480

    /// 加载还没有的缩略图（之前失败的会再试一次）；任务取消时停止
    func load(_ album: ImageAlbum) async {
        failed = []
        let missing = album.items.indices.filter { images[$0] == nil }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        await withTaskGroup(of: (Int, CGImage?).self) { group in
            var next = 0
            func addNext() {
                guard next < missing.count, !Task.isCancelled else { return }
                let i = missing[next]
                let urls = album.items[i].thumbnailURLs
                let referer = album.referer
                next += 1
                group.addTask { (i, await Self.fetch(urls, referer: referer, session: session)) }
            }
            for _ in 0..<Self.maxConcurrent { addNext() }
            for await (i, image) in group {
                if let image { images[i] = image } else if !Task.isCancelled { failed.insert(i) }
                addNext()
            }
        }
    }

    nonisolated private static func fetch(_ urls: [URL], referer: String?, session: URLSession) async -> CGImage? {
        for url in urls {
            if Task.isCancelled { return nil }
            var req = URLRequest(url: url)
            if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
            req.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 20
            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let src = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) { return image }
        }
        return nil
    }
}

/// 「选择要下载的内容」窗口：独立窗口，可调大小；主窗口关闭时一起关闭
@MainActor
final class AlbumPickerWindow {
    private var window: NSWindow?
    private var observer: NSObjectProtocol?

    func show(_ view: AlbumPickerView) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let main = NSApp.keyWindow
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.minSize]
        let w = NSWindow(contentViewController: host)
        w.title = "选择要下载的内容"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 760, height: 640))
        w.center()
        window = w
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil,
                                                          queue: .main) { [weak self, weak w, weak main] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let closing else { return }
                if closing === w { self.forget() } else if closing === main { self.close() }
            }
        }
        w.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    private func forget() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        window?.contentViewController = nil   // 停止加载缩略图
        window = nil
    }
}

/// 挑选窗口里勾选了哪些项（从 0 开始的序号）。
/// 不用 @State：新版 SDK 里它是宏，只装命令行工具时没有对应插件，编译不了。
@MainActor
final class AlbumSelection: ObservableObject {
    @Published var items: Set<Int> = []
}

struct AlbumPickerView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var thumbnails: AlbumThumbnails
    let album: ImageAlbum
    let close: () -> Void
    @StateObject private var chosen = AlbumSelection()
    private var selection: Set<Int> { chosen.items }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("全选") { chosen.items = Set(album.items.indices) }
                    .disabled(selection.count == album.items.count)
                Button("全不选") { chosen.items = [] }
                    .disabled(selection.isEmpty)
                Spacer()
                Text("已选 \(selection.count) / 共 \(album.items.count) 项").foregroundStyle(.secondary)
            }
            .padding(14)
            Divider()

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14)], spacing: 14) {
                    ForEach(album.items.indices, id: \.self) { card($0) }
                }
                .padding(14)
            }

            Divider()
            HStack(spacing: 12) {
                status
                Spacer(minLength: 8)
                Button("取消") { close() }
                    .keyboardShortcut(.cancelAction)
                Button("下载所选（\(selection.count)）") {
                    // 开始下载就关掉窗口，进度和结果在主界面显示；在提示框里点了「取消」则留着
                    if model.downloadAlbum(only: selection) { close() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty || model.isBusy)
            }
            .padding(14)
        }
        .frame(minWidth: 480, minHeight: 420)
        .task { await thumbnails.load(album) }
    }

    /// 单独下载某一项时窗口不关，在底部显示进度和结果
    @ViewBuilder private var status: some View {
        if model.isDownloading {
            ProgressView().controlSize(.small)
            Text(model.statusText).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Button("停止下载") { model.cancel() }
        } else if !model.errorText.isEmpty {
            Text(model.errorText).font(.callout).foregroundStyle(.red).lineLimit(2).help(model.errorText)
        } else if model.savedFile != nil || model.photosSaved > 0 {
            Text(model.statusText).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(model.statusText)
        }
    }

    private func card(_ i: Int) -> some View {
        let item = album.items[i]
        let selected = selection.contains(i)
        return VStack(spacing: 8) {
            thumbnail(i)
                .frame(maxWidth: .infinity)
                .frame(height: 220)
                .background(Color.black.opacity(0.85))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topLeading) { badge(Text("\(i + 1)").bold()) }
                .overlay(alignment: .bottomTrailing) { badge(Text(item.kindText)) }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 20))
                        .foregroundStyle(.white, selected ? Color.accentColor : .white)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .padding(6)
                }
            Button {
                model.downloadAlbum(only: [i])
            } label: {
                Label("下载", systemImage: "arrow.down.circle")
            }
            .controlSize(.small)
            .disabled(model.isBusy)
            .help("只下载第 \(i + 1) 项")
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture { toggle(i) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("第 \(i + 1) 项，\(item.kindText)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: selected ? "取消勾选" : "勾选") { toggle(i) }
    }

    private func toggle(_ i: Int) {
        if selection.contains(i) { chosen.items.remove(i) } else { chosen.items.insert(i) }
    }

    @ViewBuilder private func thumbnail(_ i: Int) -> some View {
        if let image = thumbnails.images[i] {
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        } else if thumbnails.failed.contains(i) {
            Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.5))
        } else {
            ProgressView().controlSize(.small).colorScheme(.dark)
        }
    }

    private func badge(_ text: Text) -> some View {
        text.font(.caption).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
            .padding(6)
    }
}
