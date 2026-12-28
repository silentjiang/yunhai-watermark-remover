import Foundation

/// 通过内置的 yt-dlp 解析和下载 TikTok（也用于尝试解析其他来源的链接）
enum TikTokService {
    static func ytdlpURL() throws -> URL {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("yt-dlp"),
           FileManager.default.isExecutableFile(atPath: res.path) {
            return res
        }
        throw AppError("找不到内置的 yt-dlp。请用 ./build.sh 重新打包（会自动准备 yt-dlp）。")
    }

    /// 内置的精简 ffmpeg（和 yt-dlp 同在 Contents/Resources，ffprobe 也在同一目录）。
    /// 只给「其他来源」用：合并无声视频和单独音频。
    static func ffmpegURL() -> URL? {
        guard let res = Bundle.main.resourceURL?.appendingPathComponent("ffmpeg"),
              FileManager.default.isExecutableFile(atPath: res.path) else { return nil }
        return res
    }

    /// 其他来源的 yt-dlp 参数：内置 ffmpeg 位置
    static func ffmpegArgs() -> [String] {
        ffmpegURL().map { ["--ffmpeg-location", $0.path] } ?? []
    }

    /// 其他来源下载视频的格式：最高分辨率的视频 + 最佳音频合并成 mp4；
    /// 优先 H.264 时优先 avc1 视频 + m4a 音频，找不到再退回最高画质。
    static func otherVideoArgs(preferH264: Bool) -> [String] {
        let selector = preferH264
            ? "bv*[vcodec^=avc1]+ba[ext=m4a]/bv*[vcodec^=avc1]+ba/b[vcodec^=avc1]/bv*+ba/b"
            : "bv*+ba/b"
        return ["-f", selector, "-S", "res", "--merge-output-format", "mp4"]
    }

    /// 其他来源「仅下载音频」：直接取最佳 m4a（AAC）音频，不转码
    static let otherAudioArgs = ["-f", "ba[ext=m4a]/ba[acodec^=mp4a]"]

    /// platform 为 .other 时：用 yt-dlp 的 title 作为描述，错误信息不提 TikTok
    static func fetchInfo(url: URL, platform: Platform = .tiktok) async throws -> VideoInfo {
        let name = platform == .other ? "" : " TikTok "
        let tool = try ytdlpURL()
        let extra = platform == .other ? ffmpegArgs() : []
        let result = try await ProcessRunner.run(tool, ["-J", "--no-playlist", "--no-warnings"] + extra + [url.absoluteString])
        guard result.status == 0 else {
            throw AppError("解析\(name)失败：" + ytdlpErrorText(result.stderr, platform: platform))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            throw AppError("解析\(name)失败：yt-dlp 返回的数据无法识别")
        }
        let id = (obj["id"] as? String) ?? (obj["id"].map { "\($0)" } ?? "unknown")
        // 优先完整描述（含 #hashtag）；yt-dlp 的 title 可能被截断
        let desc = (obj["description"] as? String) ?? ""
        let title = (platform == .other || desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? ((obj["title"] as? String) ?? "") : desc
        let cover = (obj["thumbnail"] as? String).flatMap(URL.init(string:))
        let formats = (obj["formats"] as? [[String: Any]]) ?? []

        var candidates: [VideoCandidate] = []
        var hasM4AAudio = false
        for f in formats {
            guard let fid = f["format_id"] as? String else { continue }
            let note = ((f["format_note"] as? String) ?? "").lowercased()
            if fid == "download" || note.contains("watermark") { continue }
            let vcodec = ((f["vcodec"] as? String) ?? "").lowercased()
            let acodec = ((f["acodec"] as? String) ?? "").lowercased()
            if vcodec == "none" {                    // 纯音频（含 TikTok 原曲 audio 格式）
                let ext = ((f["ext"] as? String) ?? "").lowercased()
                if ext == "m4a" || acodec.hasPrefix("mp4a") { hasM4AAudio = true }
                continue
            }
            // TikTok：只在「同时有视频和音频」的格式里选（流程不变）。
            // 其他来源：内置 ffmpeg 可以把无声视频和单独音频合并，所以无声视频也算候选，
            // 下载时用 "bv*+ba/b" 选最高分辨率并合并。
            if acodec == "none" && platform != .other { continue }
            let w = (f["width"] as? Int) ?? 0
            let h = (f["height"] as? Int) ?? 0
            func num(_ k: String) -> Double? { (f[k] as? Double) ?? (f[k] as? Int).map(Double.init) }
            let tbr = Int(((num("tbr") ?? num("vbr")) ?? 0) * 1000)
            let isH264: Bool? = vcodec.isEmpty ? nil : (vcodec.hasPrefix("avc") || vcodec.hasPrefix("h264"))
            candidates.append(VideoCandidate(width: w, height: h, bitrate: tbr, isH264: isH264,
                                             label: fid, source: .ytdlpFormat(fid)))
        }
        if candidates.isEmpty {
            throw AppError("没有找到无水印的视频格式（可能是图文帖或该视频不可下载）")
        }
        return VideoInfo(platform: platform, id: id, title: title, coverURL: cover,
                         pageURL: url, candidates: candidates, hasM4AAudio: hasM4AAudio)
    }

    /// formatArgs 为 nil 时用 "-f formatID"（TikTok）；其他来源传入 otherVideoArgs / otherAudioArgs
    static func download(info: VideoInfo, formatID: String, formatArgs: [String]? = nil, to dest: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let tool = try ytdlpURL()
        // yt-dlp 的输出模板里 % 有特殊含义
        let template = dest.path.replacingOccurrences(of: "%", with: "%%")
        let fmt = formatArgs ?? ["-f", formatID]
        let extra = info.platform.usesFFmpeg ? ffmpegArgs() : []
        let args = fmt + extra + ["--no-playlist", "--no-warnings", "--no-part",
                    "--newline", "--progress-template", "download:%(progress._percent_str)s",
                    "-o", template, info.pageURL.absoluteString]
        let result = try await ProcessRunner.run(tool, args) { line in
            let t = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
            if let v = Double(t) { progress(min(max(v / 100, 0), 1)) }
        }
        guard result.status == 0 else {
            throw DownloadError.fromRaw(String(decoding: result.stderr, as: UTF8.self))
        }
        guard FileManager.default.fileExists(atPath: dest.path) else {
            DownloadErrorText.log("yt-dlp 没有生成文件：\(dest.path)")
            throw DownloadError(reason: DownloadErrorText.other)
        }
        return dest
    }

    static func ytdlpErrorText(_ data: Data, platform: Platform = .tiktok) -> String {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n").map(String.init)
        let err = lines.last { $0.contains("ERROR") } ?? lines.last ?? ""
        let lower = err.lowercased()
        if lower.contains("unable to download webpage") || lower.contains("timed out") || lower.contains("connection") {
            return platform == .tiktok ? "网络连接失败，请检查网络（TikTok 在部分地区需要代理）。\n\(err)"
                : "网络连接失败，请检查网络。\n\(err)"
        }
        if lower.contains("private") { return "该视频是私密视频，无法下载。" }
        if lower.contains("unsupported url") { return "不支持的链接。" }
        if lower.contains("not available") || lower.contains("removed") { return "视频不存在或已被删除。\n\(err)" }
        return err.isEmpty ? "未知错误" : err
    }
}

/// 运行子进程，逐行回调 stdout
enum ProcessRunner {
    struct Result { var status: Int32; var stdout: Data; var stderr: Data }

    static func run(_ exe: URL, _ args: [String],
                    onLine: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        let process = Process()
        process.executableURL = exe
        process.arguments = args
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Result, Error>) in
                DispatchQueue.global().async {
                    do { try process.run() } catch {
                        c.resume(throwing: AppError("无法启动 yt-dlp：\(error.localizedDescription)"))
                        return
                    }
                    var errData = Data()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global().async {
                        errData = err.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    var outData = Data()
                    var buffer = Data()
                    let handle = out.fileHandleForReading
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        outData.append(chunk)
                        if let onLine {
                            buffer.append(chunk)
                            while let nl = buffer.firstIndex(of: 0x0A) {
                                let lineData = buffer[buffer.startIndex..<nl]
                                buffer.removeSubrange(buffer.startIndex...nl)
                                onLine(String(decoding: lineData, as: UTF8.self))
                            }
                        }
                    }
                    process.waitUntilExit()
                    group.wait()
                    c.resume(returning: Result(status: process.terminationStatus, stdout: outData, stderr: errData))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
