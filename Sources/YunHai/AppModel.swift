import Foundation
import AppKit

@MainActor
final class AppModel: ObservableObject {
    @Published var inputText = ""
    @Published var info: VideoInfo?
    @Published var isParsing = false
    @Published var isDownloading = false
    @Published var progress: Double = 0
    @Published var statusText = ""
    @Published var errorText = ""
    @Published var savedFile: URL?

    private var task: Task<Void, Never>?

    /// 画质设置由 Prefs 统一管理（主界面和设置窗口共用）
    var selected: VideoCandidate? { info?.best(Prefs.qualityMode) }
    var isBusy: Bool { isParsing || isDownloading }

    func parse() {
        task?.cancel()
        errorText = ""
        statusText = ""
        info = nil
        savedFile = nil
        progress = 0

        guard let url = LinkParser.firstURL(in: inputText) else {
            errorText = "没有在文字中找到链接。请粘贴抖音或 TikTok 的分享文字/链接。"
            return
        }
        guard let platform = Platform.detect(url) else {
            errorText = "暂不支持这个网站的链接：\(url.host ?? url.absoluteString)\n目前只支持抖音和 TikTok。"
            return
        }

        isParsing = true
        statusText = "正在解析\(platform.rawValue)链接…"
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.isParsing = false }
            do {
                let result: VideoInfo
                switch platform {
                case .tiktok:
                    result = try await TikTokService.fetchInfo(url: url)
                case .douyin:
                    result = try await DouyinService.fetchInfo(url: url) { [weak self] in
                        self?.statusText = "抖音可能需要验证，请在弹出的窗口里完成滑块，完成后会自动继续。"
                    }
                }
                self.info = result
                self.statusText = "解析成功"
            } catch is CancellationError {
                self.statusText = ""
            } catch {
                self.statusText = ""
                self.errorText = error.localizedDescription
            }
        }
    }

    enum Mode { case video, audio }

    func download(_ mode: Mode = .video) {
        guard let info, let cand = selected else { return }
        task?.cancel()
        errorText = ""
        savedFile = nil
        progress = 0
        isDownloading = true
        statusText = mode == .video ? "正在下载 \(cand.resolutionText)…" : "正在下载视频（用于提取音频）…"

        task = Task { [weak self] in
            guard let self else { return }
            defer { self.isDownloading = false }
            var cleanup: [URL] = []      // 失败时删除
            var tempDir: URL?
            do {
                let dest = try FileNaming.uniqueDestination(baseName: info.fileBaseName,
                                                            ext: mode == .video ? "mp4" : "m4a")
                // 音频模式：先下到临时目录，导出后删除
                let videoPath: URL
                if mode == .video {
                    videoPath = dest.url
                } else {
                    let t = FileManager.default.temporaryDirectory
                        .appendingPathComponent("YunHai-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
                    tempDir = t
                    videoPath = t.appendingPathComponent("video.mp4")
                }
                cleanup.append(dest.url)

                let scale = mode == .video ? 1.0 : 0.9
                weak let model = self
                let onProgress: @Sendable (Double) -> Void = { p in
                    Task { @MainActor in model?.progress = p * scale }
                }
                switch cand.source {
                case .ytdlpFormat(let fid):
                    _ = try await TikTokService.download(info: info, formatID: fid, to: videoPath, progress: onProgress)
                case .urls(let urls):
                    _ = try await DouyinService.download(urls: urls, to: videoPath, progress: onProgress)
                }

                if mode == .audio {
                    self.statusText = "正在提取音频…"
                    self.progress = 0.9
                    try await AudioExtractor.extractAudio(from: videoPath, to: dest.url)
                }

                let wroteTxt = dest.truncated && Prefs.saveFullDescTxt
                if wroteTxt {
                    // 文件名放不下完整描述，另存一份原文
                    do {
                        try info.title.write(to: dest.textURL, atomically: true, encoding: .utf8)
                    } catch {
                        self.errorText = "描述太长被截断，但保存完整描述 .txt 失败：\(error.localizedDescription)"
                    }
                }

                if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
                self.progress = 1
                self.savedFile = dest.url
                self.statusText = "下载完成：\(dest.url.lastPathComponent)"
                    + (wroteTxt ? "\n（描述过长，文件名已截断，完整描述另存为同名 .txt）"
                       : dest.truncated ? "\n（描述过长，文件名已截断）" : "")
            } catch {
                for u in cleanup { try? FileManager.default.removeItem(at: u) }
                if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
                if error is CancellationError {
                    self.statusText = "已取消"
                } else {
                    self.statusText = ""
                    self.errorText = error.localizedDescription
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    func revealInFinder() {
        guard let savedFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([savedFile])
    }

    func pasteFromClipboard() {
        if let s = NSPasteboard.general.string(forType: .string) { inputText = s }
    }
}
