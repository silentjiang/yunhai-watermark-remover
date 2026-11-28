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
    /// 「解析失败」提示框（没找到链接，或其他来源解析失败时弹出）
    @Published var showParseFailedAlert = false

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
            showParseFailedAlert = true
            return
        }
        // 不是抖音 / TikTok 的链接：用内置 yt-dlp 尝试解析
        let platform = Platform.detect(url) ?? .other

        isParsing = true
        statusText = platform == .other ? "正在解析链接…" : "正在解析\(platform.rawValue)链接…"
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.isParsing = false }
            do {
                let result: VideoInfo
                switch platform {
                case .tiktok:
                    result = try await TikTokService.fetchInfo(url: url)
                case .other:
                    do {
                        result = try await TikTokService.fetchInfo(url: url, platform: .other)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // yt-dlp 报错，或没有音视频合一的格式
                        if Task.isCancelled { throw CancellationError() }
                        self.statusText = ""
                        self.showParseFailedAlert = true
                        return
                    }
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

    enum Mode {
        case video      // 下载视频
        case audio      // 仅下载音频（视频下到临时目录，导出后删除）
        case both       // 音视频同时下载（只联网下载一次视频，再从中导出音频）
    }

    func download(_ mode: Mode = .video) {
        guard let info, let cand = selected else { return }
        task?.cancel()
        errorText = ""
        savedFile = nil
        progress = 0
        isDownloading = true
        statusText = mode == .audio ? "正在下载视频（用于提取音频）…" : "正在下载 \(cand.resolutionText)…"

        task = Task { [weak self] in
            guard let self else { return }
            defer { self.isDownloading = false }
            var tempDir: URL?
            var videoKept: URL?          // 已下好、需要保留的视频
            var step = "下载视频"
            var dest: FileNaming.Destination?
            do {
                let exts: [String]
                switch mode {
                case .video: exts = ["mp4"]
                case .audio: exts = ["m4a"]
                case .both:  exts = ["mp4", "m4a"]
                }
                let d = try FileNaming.uniqueDestination(baseName: info.fileBaseName, exts: exts)
                dest = d

                // 视频保存位置：仅音频时放临时目录
                let videoPath: URL
                if mode == .audio {
                    let t = FileManager.default.temporaryDirectory
                        .appendingPathComponent("YunHai-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
                    tempDir = t
                    videoPath = t.appendingPathComponent("video.mp4")
                } else {
                    videoPath = d.url("mp4")
                }

                // 其他来源「仅下载音频」且有 m4a 音频：直接下载音频，不经过视频
                let directAudio = mode == .audio && info.platform == .other && info.hasM4AAudio
                if directAudio { step = "下载音频" }

                // 进度：只下视频时下载占 100%；需要导出音频时下载占 90%，导出占 10%
                let scale = (mode == .video || directAudio) ? 1.0 : 0.9
                weak let model = self
                // 其他来源合并下载时 yt-dlp 会先后下载视频和音频，进度只增不减
                let onProgress: @Sendable (Double) -> Void = { p in
                    Task { @MainActor in
                        guard let model else { return }
                        model.progress = max(model.progress, p * scale)
                    }
                }
                switch cand.source {
                case .ytdlpFormat(let fid) where info.platform == .other:
                    if directAudio {
                        self.statusText = "正在下载音频…"
                        _ = try await TikTokService.download(info: info, formatID: fid,
                                                             formatArgs: TikTokService.otherAudioArgs,
                                                             to: d.url("m4a"), progress: onProgress)
                    } else {
                        let args = TikTokService.otherVideoArgs(preferH264: Prefs.qualityMode == .preferH264)
                        _ = try await TikTokService.download(info: info, formatID: fid, formatArgs: args,
                                                             to: videoPath, progress: onProgress)
                    }
                case .ytdlpFormat(let fid):
                    _ = try await TikTokService.download(info: info, formatID: fid, to: videoPath, progress: onProgress)
                case .urls(let urls):
                    _ = try await DouyinService.download(urls: urls, to: videoPath, progress: onProgress)
                }
                if mode != .audio { videoKept = videoPath }

                if mode != .video && !directAudio {
                    step = "提取音频"
                    self.statusText = "正在提取音频…"
                    self.progress = 0.9
                    try await AudioExtractor.extractAudio(from: videoPath, to: d.url("m4a"))
                }

                let wroteTxt = self.writeTxtIfNeeded(d, title: info.title)
                if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
                self.progress = 1
                // 「在访达中显示」选中视频（仅音频时选中音频）
                self.savedFile = mode == .audio ? d.url("m4a") : d.url("mp4")
                let names = exts.map { d.url($0).lastPathComponent }.joined(separator: "\n")
                self.statusText = "下载完成：\(names)"
                    + (wroteTxt ? "\n（描述过长，文件名已截断，完整描述另存为同名 .txt）"
                       : d.truncated ? "\n（描述过长，文件名已截断）" : "")
            } catch {
                if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
                // 删掉没完成的文件；视频已下好就保留
                if let dest {
                    if mode != .video { try? FileManager.default.removeItem(at: dest.url("m4a")) }
                    if videoKept == nil, mode != .audio { try? FileManager.default.removeItem(at: dest.url("mp4")) }
                }
                if let videoKept, let dest {
                    _ = self.writeTxtIfNeeded(dest, title: info.title)
                    self.savedFile = videoKept
                }
                if error is CancellationError {
                    self.statusText = videoKept != nil ? "已取消提取音频（视频已保存：\(videoKept!.lastPathComponent)）" : "已取消"
                } else {
                    self.statusText = ""
                    // 每条提示只加一层前缀
                    if step == "提取音频" {
                        // AudioExtractor 的错误自带「提取音频失败：」等说明
                        let msg = error.localizedDescription
                        self.errorText = videoKept.map { "视频已保存（\($0.lastPathComponent)），但\(msg)" } ?? msg
                    } else if let e = error as? DownloadError {
                        let prefix = mode == .audio ? "音频下载失败：" : mode == .both ? "视频下载失败：" : "下载失败："
                        self.errorText = prefix + e.reason
                    } else if error is AppError {
                        // 下载前的中文提示（下载文件夹不可用、找不到 yt-dlp 等），原样显示
                        self.errorText = error.localizedDescription
                    } else {
                        let e = DownloadError.fromSystemError(error)
                        let prefix = mode == .audio ? "音频下载失败：" : mode == .both ? "视频下载失败：" : "下载失败："
                        self.errorText = prefix + e.reason
                    }
                }
            }
        }
    }

    /// 截断时另存一份完整描述（每次下载只存一份）
    private func writeTxtIfNeeded(_ d: FileNaming.Destination, title: String) -> Bool {
        guard d.truncated && Prefs.saveFullDescTxt else { return false }
        do {
            try title.write(to: d.textURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            errorText = "描述太长被截断，但保存完整描述 .txt 失败：\(error.localizedDescription)"
            return false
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
