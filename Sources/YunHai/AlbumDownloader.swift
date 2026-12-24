import Foundation
import AVFoundation

/// 抖音图集里的一项：一张图，实况图（或短视频片段）另带一段视频
struct AlbumItem {
    var imageURLs: [URL]
    var videoURLs: [URL]
    /// 抖音标记的真正实况图（live_photo_type=1）；普通短视频片段为 false
    var isLivePhoto = false
    var hasVideo: Bool { !videoURLs.isEmpty }
}

struct ImageAlbum {
    var items: [AlbumItem]
    /// 作品背景音乐；没有时为空
    var musicURLs: [URL]

    /// 真正的实况图
    var liveCount: Int { items.filter { $0.hasVideo && $0.isLivePhoto }.count }
    /// 普通短视频片段
    var clipCount: Int { items.filter { $0.hasVideo && !$0.isLivePhoto }.count }
    /// 要下载的文件总数（图片 + 实况视频 + 短视频）
    var fileCount: Int { items.count + liveCount + clipCount }
    var summary: String {
        var parts: [String] = []
        if liveCount > 0 { parts.append("实况 \(liveCount) 段") }
        if clipCount > 0 { parts.append("短视频 \(clipCount) 段") }
        return "图集 \(items.count) 张" + (parts.isEmpty ? "" : "（含\(parts.joined(separator: "、"))）")
    }
}

/// 下载图集：全部图片和实况视频，或只下载背景音乐
enum AlbumDownloader {
    struct Result {
        /// 已保存的文件（按编号排序）
        var files: [URL] = []
        /// 多个文件时所在的「描述」文件夹；单张图时为 nil
        var folder: URL?
        var failedCount = 0
        /// 另外生成的苹果实况照片组数，和没做成的组数
        var livePhotoCount = 0
        var livePhotoFailed = 0
        var lastError: DownloadError?
        var cancelled = false
        var truncated = false
        var txt: URL?
    }

    static let livePhotoFolderName = "实况照片（可导入照片）"
    static let maxAttempts = 3
    private static let maxConcurrent = 3

    private struct Job {
        var name: String        // 不带扩展名，例如 "01"
        var urls: [URL]
        var isVideo: Bool
    }

    /// dir 为 nil 时用设置里的下载文件夹。progress：(已完成文件数, 总数)
    static func downloadAll(info: VideoInfo, album: ImageAlbum, in dir: URL? = nil,
                            progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Result {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }

        // 只有一张图、没有实况：直接存成「描述.jpg」
        if album.fileCount == 1, let item = album.items.first {
            let file = try await fetch(item.imageURLs, to: temp.appendingPathComponent("image"))
            let d = try FileNaming.uniqueDestination(baseName: info.fileBaseName, exts: [imageExt(file)], in: dir)
            try move(file, to: d.url)
            progress(1, 1)
            return Result(files: [d.url], truncated: d.truncated,
                          txt: d.truncated ? writeTxt(info.title, to: d.textURL) : nil)
        }

        let digits = max(2, String(album.items.count).count)
        var jobs: [Job] = []
        for (i, item) in album.items.enumerated() {
            let name = jobName(i, digits: digits)
            jobs.append(Job(name: name, urls: item.imageURLs, isVideo: false))
            if item.hasVideo { jobs.append(Job(name: name, urls: item.videoURLs, isVideo: true)) }
        }

        let (folder, truncated) = try FileNaming.createUniqueFolder(baseName: info.fileBaseName, in: dir)
        var result = Result(folder: folder, truncated: truncated)
        let total = jobs.count

        await withTaskGroup(of: Swift.Result<URL, Error>.self) { group in
            var next = 0
            func addNext() {
                guard next < jobs.count, !Task.isCancelled else { return }
                let job = jobs[next]
                let tmp = temp.appendingPathComponent("\(next)")
                next += 1
                group.addTask {
                    do {
                        let file = try await fetch(job.urls, to: tmp)
                        let ext = job.isVideo ? "mp4" : imageExt(file)
                        let dest = folder.appendingPathComponent("\(job.name).\(ext)")
                        try move(file, to: dest)
                        return .success(dest)
                    } catch {
                        return .failure(error)
                    }
                }
            }
            for _ in 0..<maxConcurrent { addNext() }
            for await r in group {
                switch r {
                case .success(let url):
                    result.files.append(url)
                    progress(result.files.count, total)
                case .failure(let error):
                    if !(error is CancellationError) {
                        result.failedCount += 1
                        result.lastError = DownloadError.fromSystemError(error)
                    }
                }
                addNext()
            }
        }
        result.cancelled = Task.isCancelled && result.files.count + result.failedCount < total
        result.files.sort { $0.lastPathComponent < $1.lastPathComponent }

        if !result.cancelled { await makeLivePhotos(names: album.items.indices.filter { album.items[$0].isLivePhoto }
            .map { jobName($0, digits: digits) }, folder: folder, result: &result) }

        if result.files.isEmpty {
            // 一个都没下成：删掉刚建的空文件夹（里面有东西时 rmdir 会失败，不会误删）
            rmdir(folder.path)
            result.folder = nil
        } else if truncated {
            result.txt = writeTxt(info.title, to: folder.appendingPathComponent("完整描述.txt"))
        }
        return result
    }

    private static func jobName(_ index: Int, digits: Int) -> String {
        let n = String(index + 1)
        return String(repeating: "0", count: digits - n.count) + n
    }

    /// 把图和视频都下载成功的实况项另外做成苹果实况照片；做不成不影响已下载的文件
    private static func makeLivePhotos(names: [String], folder: URL, result: inout Result) async {
        let out = folder.appendingPathComponent(livePhotoFolderName, isDirectory: true)
        for name in names {
            if Task.isCancelled { break }
            let own = result.files.filter { $0.deletingPathExtension().lastPathComponent == name }
            guard let video = own.first(where: { $0.pathExtension == "mp4" }),
                  let image = own.first(where: { $0.pathExtension != "mp4" }) else { continue }
            do {
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                try await LivePhotoMaker.make(image: image, video: video,
                                              jpg: out.appendingPathComponent("IMG_\(name).JPG"),
                                              mov: out.appendingPathComponent("IMG_\(name).MOV"))
                result.livePhotoCount += 1
            } catch {
                DownloadErrorText.log("生成实况照片失败：\(error)")
                result.livePhotoFailed += 1
            }
        }
        if result.livePhotoCount == 0 { rmdir(out.path) }   // 只会删掉空文件夹
    }

    /// 只下载背景音乐，按实际格式定扩展名
    static func downloadMusic(info: VideoInfo, album: ImageAlbum, in dir: URL? = nil) async throws -> Result {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        var file = try await fetch(album.musicURLs, to: temp.appendingPathComponent("music"))
        var ext = audioExt(file)
        if ext == "m4a" {
            // AVFoundation 靠扩展名识别格式；如果是带画面的 mp4，只取音轨
            let mp4 = temp.appendingPathComponent("music.mp4")
            try move(file, to: mp4)
            file = mp4
            let tracks = (try? await AVURLAsset(url: mp4).loadTracks(withMediaType: .video)) ?? []
            if !tracks.isEmpty {
                let out = temp.appendingPathComponent("audio.m4a")
                try await AudioExtractor.extractAudio(from: mp4, to: out)
                file = out
            }
            ext = "m4a"
        }
        try Task.checkCancellation()
        let d = try FileNaming.uniqueDestination(baseName: info.fileBaseName, exts: [ext], in: dir)
        try move(file, to: d.url)
        return Result(files: [d.url], truncated: d.truncated,
                      txt: d.truncated ? writeTxt(info.title, to: d.textURL) : nil)
    }

    // MARK: - 单个文件

    /// 依次尝试所有地址，整轮失败后稍等再来，至少 maxAttempts 轮
    private static func fetch(_ urls: [URL], to dest: URL) async throws -> URL {
        var lastError: Error = DownloadError(reason: DownloadErrorText.other)
        guard !urls.isEmpty else { throw lastError }
        for attempt in 1...maxAttempts {
            for url in urls {
                try Task.checkCancellation()
                var req = URLRequest(url: url)
                req.setValue("https://www.douyin.com/", forHTTPHeaderField: "Referer")
                req.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
                do {
                    return try await HTTPDownloader.download(req, to: dest, progress: { _ in })
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lastError = error
                }
            }
            if attempt < maxAttempts {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
            }
        }
        throw lastError
    }

    private static func makeTempDir() throws -> URL {
        let t = FileManager.default.temporaryDirectory
            .appendingPathComponent("YunHai-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
        return t
    }

    private static func move(_ from: URL, to: URL) throws {
        do { try FileManager.default.moveItem(at: from, to: to) } catch { throw DownloadError.fromSystemError(error) }
    }

    /// 按设置决定是否另存完整描述；没写成返回 nil
    private static func writeTxt(_ title: String, to url: URL) -> URL? {
        guard Prefs.saveFullDescTxt else { return nil }
        do {
            try title.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            DownloadErrorText.log("保存完整描述失败：\(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - 按文件头判断格式

    private static func head(_ url: URL) -> [UInt8] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        return [UInt8]((try? h.read(upToCount: 16)) ?? Data())
    }

    private static func ascii(_ b: [UInt8], _ range: Range<Int>) -> String {
        b.count >= range.upperBound ? String(decoding: b[range], as: UTF8.self) : ""
    }

    static func imageExt(_ url: URL) -> String {
        let b = head(url)
        if b.starts(with: [0xFF, 0xD8]) { return "jpg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if ascii(b, 0..<3) == "GIF" { return "gif" }
        if ascii(b, 0..<4) == "RIFF", ascii(b, 8..<12) == "WEBP" { return "webp" }
        if ascii(b, 4..<8) == "ftyp" { return ascii(b, 8..<12).hasPrefix("avi") ? "avif" : "heic" }
        return "jpg"
    }

    static func audioExt(_ url: URL) -> String {
        let b = head(url)
        if ascii(b, 4..<8) == "ftyp" { return "m4a" }
        if ascii(b, 0..<3) == "ID3" { return "mp3" }
        if ascii(b, 0..<4) == "OggS" { return "ogg" }
        if ascii(b, 0..<4) == "fLaC" { return "flac" }
        if ascii(b, 0..<4) == "RIFF", ascii(b, 8..<12) == "WAVE" { return "wav" }
        // 帧同步字：layer 位为 0 是 ADTS（AAC），否则是 MP3
        if b.count > 1, b[0] == 0xFF, b[1] & 0xF0 == 0xF0, b[1] & 0x06 == 0 { return "aac" }
        return "mp3"
    }
}
