import Foundation

enum Platform: String {
    case douyin = "抖音"
    case tiktok = "TikTok"
    case kuaishou = "快手"
    case x = "X"
    case instagram = "Instagram"
    /// 其他网站：用内置 yt-dlp 尝试解析
    case other = "其他来源"

    static func detect(_ url: URL) -> Platform? {
        guard let host = url.host?.lowercased() else { return nil }
        func matches(_ d: String) -> Bool { host == d || host.hasSuffix("." + d) }
        if matches("douyin.com") || matches("iesdouyin.com") { return .douyin }
        if matches("tiktok.com") { return .tiktok }
        if matches("kuaishou.com") || matches("gifshow.com") || matches("chenzhongtech.com") { return .kuaishou }
        if matches("x.com") || matches("twitter.com") { return .x }
        if matches("instagram.com") || matches("instagr.am") { return .instagram }
        return nil
    }

    /// 下载时要用内置 ffmpeg（合并单独的视频和音频）
    var usesFFmpeg: Bool { self == .other || self == .instagram }
}

/// 一个可下载的清晰度选项
struct VideoCandidate {
    enum Source {
        case ytdlpFormat(String)   // TikTok / Instagram / 其他来源：yt-dlp format_id（Instagram 可能是「视频+音频」）
        case urls([URL])           // 抖音：直链（按顺序尝试）
    }
    var width: Int
    var height: Int
    var bitrate: Int
    var isH264: Bool?          // nil = 未知
    var label: String          // 例如 "1080p" / format_id
    var source: Source

    var pixels: Int { width * height }
    var resolutionText: String {
        if width > 0 && height > 0 { return "\(width)×\(height)" }
        return "未知分辨率"
    }
}

struct VideoInfo {
    var platform: Platform
    var id: String
    var title: String
    var coverURL: URL?
    var pageURL: URL
    var candidates: [VideoCandidate]
    /// 有单独的 m4a（AAC）音频格式（其他来源「仅下载音频」时直接下载它）
    var hasM4AAudio = false
    /// 抖音图集；普通视频为 nil（图集没有 candidates）
    var album: ImageAlbum?

    /// 最高画质：宽×高 最大，其次码率最大。
    /// 优先 H.264：只在 H.264 里按同样规则选；找不到 H.264 就退回最高画质。
    func best(_ mode: QualityMode) -> VideoCandidate? {
        var pool = candidates
        if mode == .preferH264 {
            let h264 = pool.filter { $0.isH264 == true }
            if !h264.isEmpty { pool = h264 }
        }
        return pool.max { a, b in
            if a.pixels != b.pixels { return a.pixels < b.pixels }
            return a.bitrate < b.bitrate
        }
    }

    /// 用于文件名的描述；为空时用「抖音视频」/「TikTok视频」/「视频」。
    /// 文件名里不放任何时间或日期，重名靠 " (2)"、" (3)" 区分。
    var fileBaseName: String {
        let t = FileNaming.normalize(title)
        if !t.isEmpty { return t }
        switch platform {
        case .douyin: return album == nil ? "抖音视频" : "抖音图集"
        case .tiktok: return "TikTok视频"
        case .kuaishou: return "快手视频"
        case .x: return album == nil ? "X视频" : "X图片"
        case .instagram: return album == nil ? "Instagram视频" : "Instagram图片"
        case .other: return "视频"
        }
    }
}

enum QualityMode: String, CaseIterable, Identifiable {
    case highest
    case preferH264
    var id: String { rawValue }
    var title: String {
        switch self {
        case .highest: return "最高画质"
        case .preferH264: return "优先 H.264（兼容性更好）"
        }
    }
}

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum LinkParser {
    /// 从分享文字中提取第一个 http(s) 链接
    static func firstURL(in text: String) -> URL? {
        let pattern = #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return nil }
        var s = String(text[r])
        // 去掉结尾常见的标点
        while let last = s.last, ".,;!)]'".contains(last) { s.removeLast() }
        return URL(string: s).map(normalize)
    }

    /// 和「上一次解析的链接」完全一样（两边都是 firstURL 规范化之后的结果）
    static func isSameAsLast(_ url: URL, last: String?) -> Bool {
        guard let last, !last.isEmpty else { return false }
        return url.absoluteString == last
    }

    /// 规范化少数网站的链接，让 yt-dlp 能识别：
    /// B 站国际版 bilibili.com/en/video/BV… → bilibili.com/video/BV…，并去掉 share_source 等分享跟踪参数。
    static func normalize(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(),
              host == "bilibili.com" || host.hasSuffix(".bilibili.com"),
              var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        if c.path.lowercased().hasPrefix("/en/video/") {
            c.path = "/video/" + c.path.dropFirst("/en/video/".count)
        }
        let tracking: Set<String> = ["share_source", "share_medium", "share_plat", "share_session_id",
                                     "share_tag", "share_from", "spm_id_from", "vd_source", "unique_k",
                                     "bbid", "ts", "timestamp"]
        if let items = c.queryItems {
            let kept = items.filter { !tracking.contains($0.name.lowercased()) }
            c.queryItems = kept.isEmpty ? nil : kept
        }
        return c.url ?? url
    }
}

enum FileNaming {
    /// 名字主体最多 230 字节（UTF-8），给 " (2)" 和扩展名留余地（macOS 上限 255 字节）
    static let maxBaseBytes = 230

    /// 换行/制表符→空格，合并连续空格，只替换 macOS 非法字符
    static func normalize(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "\n", "\r", "\r\n", "\t", "\u{2028}", "\u{2029}": out.append(" ")
            case "/": out.append("／")
            case ":": out.append("：")
            default:
                if ch.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .control }) {
                    out.append(" ")
                } else {
                    out.append(ch)
                }
            }
        }
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        out = out.trimmingCharacters(in: .whitespaces)
        // 以 . 开头会变成隐藏文件
        while out.hasPrefix(".") { out.removeFirst() }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// 在字符边界截断到 maxBytes 字节；返回 (结果, 是否被截断)
    static func truncateUTF8(_ s: String, maxBytes: Int) -> (String, Bool) {
        if s.utf8.count <= maxBytes { return (s, false) }
        var out = ""
        var bytes = 0
        for ch in s {   // Character = 完整字形簇，不会切坏 emoji / 中文
            let n = String(ch).utf8.count
            if bytes + n > maxBytes { break }
            out.append(ch)
            bytes += n
        }
        return (out.trimmingCharacters(in: .whitespaces), true)
    }

    /// 当前设置的下载文件夹；不存在就创建，并检查写权限
    static func outputDirectory() throws -> URL {
        let dir = Prefs.downloadDirectory
        let path = Prefs.displayPath(dir)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) {
            if !isDir.boolValue {
                throw AppError("下载位置「\(path)」是一个文件，不是文件夹。请点「更改…」换一个下载文件夹。")
            }
        } else {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                throw AppError("无法创建下载文件夹「\(path)」：\(error.localizedDescription)\n请点「更改…」换一个下载文件夹。")
            }
        }
        if !FileManager.default.isWritableFile(atPath: dir.path) {
            throw AppError("没有写入「\(path)」的权限。请点「更改…」换一个下载文件夹。")
        }
        return dir
    }

    struct Destination {
        /// 不带扩展名的完整路径（文件夹 + 名字主体，可能含 " (n)"）
        var stem: URL
        var primaryExt: String
        var truncated: Bool

        func url(_ ext: String) -> URL {
            stem.deletingLastPathComponent().appendingPathComponent(stem.lastPathComponent + "." + ext)
        }
        /// 主文件（第一个扩展名）
        var url: URL { url(primaryExt) }
        /// 被截断时，另存完整描述的 .txt 路径（与媒体文件同名）
        var textURL: URL { url("txt") }
    }

    /// 返回不会覆盖已有文件的名字主体；同名时加 " (2)"、" (3)"。
    /// 传入多个扩展名时（例如视频+音频），这些文件共用同一个名字主体和同一个 " (n)"，保持配对。
    /// dir 为 nil 时用设置里的下载文件夹。
    static func uniqueDestination(baseName: String, exts: [String], in dir: URL? = nil) throws -> Destination {
        precondition(!exts.isEmpty)
        let dir = try dir ?? outputDirectory()
        let (base, truncated) = truncateUTF8(baseName, maxBytes: maxBaseBytes)
        let safeBase = base.isEmpty ? "video" : base
        // 截断时还会写同名 .txt，也要避开
        let checkExts = truncated ? exts + ["txt"] : exts
        func taken(_ name: String) -> Bool {
            checkExts.contains { FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(name).\($0)").path) }
        }
        var name = safeBase
        var n = 2
        while taken(name) {
            name = "\(safeBase) (\(n))"
            n += 1
        }
        return Destination(stem: dir.appendingPathComponent(name), primaryExt: exts[0], truncated: truncated)
    }

    /// 作品文件夹上的隐藏标记（扩展属性），记着作品 ID
    private static let workIDAttribute = "io.github.yunhai.work-id"

    /// 图集的「描述」文件夹（只找位置，不创建）。同一作品（按隐藏标记里的作品 ID 判断）下载过就用回原来的文件夹；
    /// 同名但不是这个作品、或没有标记的文件夹不动它，改用 " (2)"、" (3)"，避免两个作品的 01.jpg 混在一起。
    static func locateWorkFolder(baseName: String, workID: String, in dir: URL? = nil) throws
        -> (url: URL, truncated: Bool, exists: Bool) {
        let dir = try dir ?? outputDirectory()
        let (base, truncated) = truncateUTF8(baseName, maxBytes: maxBaseBytes)
        let safeBase = base.isEmpty ? "图集" : base
        var url = dir.appendingPathComponent(safeBase, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            if readWorkID(url) == workID { return (url, truncated, true) }
            url = dir.appendingPathComponent("\(safeBase) (\(n))", isDirectory: true)
            n += 1
        }
        return (url, truncated, false)
    }

    /// 新建作品文件夹，并写上作品 ID 标记
    static func createWorkFolder(_ url: URL, workID: String) throws {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            throw DownloadError.fromSystemError(error)
        }
        // 写不进标记也不影响下载，只是下次会另建文件夹
        let id = Array(workID.utf8)
        if setxattr(url.path, workIDAttribute, id, id.count, 0, 0) != 0 {
            DownloadErrorText.log("写入作品标记失败：errno \(errno)")
        }
    }

    private static func readWorkID(_ folder: URL) -> String? {
        var buf = [UInt8](repeating: 0, count: 128)
        let n = getxattr(folder.path, workIDAttribute, &buf, buf.count, 0, 0)
        return n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : nil
    }
}

let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
