import Foundation
import AVFoundation

/// 抖音图集里的一项：一张图，实况图（或短视频片段）另带一段视频
struct AlbumItem: Sendable {
    var imageURLs: [URL]
    var videoURLs: [URL]
    /// 抖音标记的真正实况图（live_photo_type=1）；普通短视频片段为 false
    var isLivePhoto = false
    /// 挑选窗口里显示缩略图用的地址（优先 webp）
    var thumbnailURLs: [URL] = []
    /// 视频时长（秒）；没有视频或抖音没给时为 nil
    var duration: Double?
    /// 这一项会存成几个文件
    var fileCount: Int { (hasImage ? 1 : 0) + (hasVideo ? 1 : 0) }
    /// 「图片」「实况 0:03」「短视频 0:05」
    var kindText: String {
        guard hasVideo else { return "图片" }
        let kind = isLivePhoto ? "实况" : (hasImage ? "短视频" : "视频")
        guard let duration, duration > 0 else { return kind }
        let s = max(1, Int(duration))
        return kind + String(format: " %d:%02d", s / 60, s % 60)
    }
    var hasVideo: Bool { !videoURLs.isEmpty }
    /// X、Instagram 多图帖子里的视频只有视频、没有单独的图片
    var hasImage: Bool { !imageURLs.isEmpty }
}

struct ImageAlbum {
    var items: [AlbumItem]
    /// 作品背景音乐；没有时为空
    var musicURLs: [URL]
    /// 下载图片和视频时带的 Referer；X、Instagram 不需要（nil）
    var referer: String? = "https://www.douyin.com/"

    /// 真正的实况图
    var liveCount: Int { items.filter { $0.hasVideo && $0.isLivePhoto }.count }
    /// 普通短视频片段
    var clipCount: Int { items.filter { $0.hasVideo && !$0.isLivePhoto }.count }
    /// 要下载的文件总数（图片 + 实况视频 + 短视频）
    var fileCount: Int { fileCount(only: nil) }
    func fileCount(only: Set<Int>?) -> Int {
        items.indices.filter { only?.contains($0) ?? true }.reduce(0) { $0 + items[$1].fileCount }
    }
    var summary: String {
        var parts: [String] = []
        if liveCount > 0 { parts.append("实况 \(liveCount) 段") }
        if clipCount > 0 { parts.append("短视频 \(clipCount) 段") }
        let videoOnly = items.filter { !$0.hasImage }.count
        if videoOnly > 0 {
            let images = items.count - videoOnly
            return images > 0 ? "共 \(items.count) 项（图片 \(images) 张、视频 \(videoOnly) 段）" : "共 \(videoOnly) 段视频"
        }
        return "图集 \(items.count) 张" + (parts.isEmpty ? "" : "（含\(parts.joined(separator: "、"))）")
    }
}

/// 下载图集：全部图片和实况视频，或只下载背景音乐
enum AlbumDownloader {
    struct Result {
        /// 这次新下载的文件（按编号排序）
        var files: [URL] = []
        /// 之前已经下载过、这次跳过的文件
        var existing: [URL] = []
        /// 多个文件时所在的「描述」文件夹；单张图、或文件夹里没有这次的文件时为 nil
        var folder: URL?
        var failedCount = 0
        /// 直接存进「照片」的实况张数；没存进去、改放文件夹的张数；是否因为没有权限
        var photosSaved = 0
        var photosFailed = 0
        var photosDenied = false
        /// 文件夹里存成苹果实况照片（NN.jpg + NN.mov）的组数，和没做成、只存了普通图片和 mp4 的组数
        var livePhotoCount = 0
        var livePhotoFailed = 0
        var lastError: DownloadError?
        var cancelled = false
        var truncated = false
        var txt: URL?
    }

    static let maxAttempts = 3
    private static let maxConcurrent = 3

    /// 要下载的一份内容：一张图、一段视频，或一组实况（图 + 视频，配对后一起存）
    private struct Job: Sendable {
        enum Kind { case image, video, live }
        var kind: Kind
        var name: String        // 不带扩展名，例如 "01"
        var item: AlbumItem
        var fileCount: Int { kind == .live ? 2 : 1 }
    }

    /// 一份内容下载（并配对）好以后在临时目录里的文件，还没放到最终位置
    private struct Outcome: Sendable {
        var job: Job
        var staged: [(url: URL, ext: String)] = []
        var errors: [Error] = []
        var livePaired: Bool?   // 实况项：是否做成了苹果实况照片
    }

    /// only：只下载这些项（从 0 开始的序号），nil 表示全部；文件名始终用原来的编号。
    /// 同一作品再次下载时放进同一个文件夹，已有的同编号文件跳过、不覆盖。
    /// livePhotos 不为 nil 时，实况照片直接存进去、不留在文件夹；存不进去的才放进文件夹。
    /// 作品文件夹等真有文件要放时才建。
    /// dir 为 nil 时用设置里的下载文件夹。progress：(已完成文件数, 需要下载的总数)
    static func downloadAll(info: VideoInfo, album: ImageAlbum, only: Set<Int>? = nil, in dir: URL? = nil,
                            livePhotos: LivePhotoStore? = nil,
                            progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Result {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }

        // 只有一张图、没有实况：直接存成「描述.jpg」
        if album.fileCount == 1, let item = album.items.first, item.hasImage {
            let file = try await fetch(item.imageURLs, to: temp.appendingPathComponent("image"), referer: album.referer)
            let d = try FileNaming.uniqueDestination(baseName: info.fileBaseName, exts: [imageExt(file)], in: dir)
            try move(file, to: d.url)
            progress(1, 1)
            return Result(files: [d.url], truncated: d.truncated,
                          txt: d.truncated ? writeTxt(info.title, to: d.textURL) : nil)
        }

        let digits = max(2, String(album.items.count).count)
        let (folder, truncated, existed) = try FileNaming.locateWorkFolder(baseName: info.fileBaseName, workID: info.id, in: dir)
        var folderReady = existed
        var result = Result(folder: folder, truncated: truncated)
        var jobs: [Job] = []
        for (i, item) in album.items.enumerated() where only?.contains(i) ?? true {
            let name = jobName(i, digits: digits)
            var own: [Job]
            if item.hasVideo && item.isLivePhoto {
                own = [Job(kind: .live, name: name, item: item)]
            } else {
                own = item.hasImage ? [Job(kind: .image, name: name, item: item)] : []
                if item.hasVideo { own.append(Job(kind: .video, name: name, item: item)) }
            }
            for job in own {
                // 要存入「照片」的实况不看文件夹里有没有
                if !(job.kind == .live && livePhotos != nil), let old = existingFiles(job, in: folder) {
                    result.existing += old
                } else {
                    jobs.append(job)
                }
            }
        }
        let total = jobs.reduce(0) { $0 + $1.fileCount }
        // 肯定有文件要放进文件夹时先建好，建不了就不用下载了
        if !folderReady, jobs.contains(where: { $0.kind != .live || livePhotos == nil }) {
            try FileNaming.createWorkFolder(folder, workID: info.id)
            folderReady = true
        }

        // 要存入「照片」的实况先放在单独的临时目录，不管结果如何最后都清掉
        var liveTemp = temp
        if livePhotos != nil {
            liveTemp = FileManager.default.temporaryDirectory
                .appendingPathComponent("云海去水印-live", isDirectory: true)
                .appendingPathComponent(info.id.filter { $0.isLetter || $0.isNumber }, isDirectory: true)
            try? FileManager.default.removeItem(at: liveTemp)
            do {
                try FileManager.default.createDirectory(at: liveTemp, withIntermediateDirectories: true)
            } catch {
                throw DownloadError.fromSystemError(error)
            }
        }
        defer {
            try? FileManager.default.removeItem(at: liveTemp)
            if livePhotos != nil { rmdir(liveTemp.deletingLastPathComponent().path) }   // 只在空的时候删得掉
        }

        var done = 0
        func fail(_ error: Error) {
            if error is CancellationError { return }
            result.failedCount += 1
            result.lastError = DownloadError.fromSystemError(error)
        }
        /// 把下好的一份内容放到最终位置：实况先试「照片」，其余和存不进去的放进作品文件夹
        func place(_ r: Outcome) async {
            r.errors.forEach(fail)
            guard !r.staged.isEmpty else { return }
            if let livePhotos, r.livePaired == true {
                switch await livePhotos.save(jpg: r.staged[0].url, mov: r.staged[1].url) {
                case .saved:
                    result.photosSaved += 1
                    done += r.staged.count
                    return
                case .denied:
                    result.photosDenied = true
                case .failed(let error):
                    DownloadErrorText.log("存入「照片」失败：\(error)")
                    result.photosFailed += 1
                }
            }
            // 文件夹里已经有完整的一组实况：留着原来的，不替换
            if r.job.kind == .live, let old = existingFiles(r.job, in: folder) {
                result.existing += old
                done += r.staged.count
                return
            }
            do {
                if !folderReady {
                    try FileNaming.createWorkFolder(folder, workID: info.id)
                    folderReady = true
                }
                for file in r.staged {
                    let dest = folder.appendingPathComponent("\(r.job.name).\(file.ext)")
                    // 有同名的旧文件（实况只剩一半时）就移到废纸篓，换成新的
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.trashItem(at: dest, resultingItemURL: nil)
                    }
                    try move(file.url, to: dest)
                    result.files.append(dest)
                    done += 1
                }
                if let paired = r.livePaired {
                    if paired { result.livePhotoCount += 1 } else { result.livePhotoFailed += 1 }
                }
            } catch {
                fail(error)
            }
        }

        await withTaskGroup(of: Outcome.self) { group in
            var next = 0
            func addNext() {
                guard next < jobs.count, !Task.isCancelled else { return }
                let job = jobs[next]
                let tmp = job.kind == .live ? liveTemp.appendingPathComponent(job.name) : temp.appendingPathComponent("\(next)")
                next += 1
                let referer = album.referer
                group.addTask { await run(job, temp: tmp, referer: referer) }
            }
            for _ in 0..<maxConcurrent { addNext() }
            for await r in group {
                let before = done
                await place(r)
                if done > before { progress(done, total) }
                addNext()
            }
        }
        result.cancelled = Task.isCancelled && done + result.failedCount < total
        result.files.sort { $0.lastPathComponent < $1.lastPathComponent }

        if result.files.isEmpty && !existed && folderReady {
            // 一个都没下成：删掉刚建的空文件夹（里面有东西时 rmdir 会失败，不会误删）
            rmdir(folder.path)
        }
        if result.files.isEmpty && result.existing.isEmpty {
            result.folder = nil   // 这次没有文件在文件夹里
        } else if truncated {
            let txt = folder.appendingPathComponent("完整描述.txt")
            if !FileManager.default.fileExists(atPath: txt.path) { result.txt = writeTxt(info.title, to: txt) }
        }
        return result
    }

    /// 这份内容在文件夹里已经完整存在时返回那些文件，否则 nil。
    /// 实况项要图和视频都在才算（视频是 .mov；当时没做成实况照片的是 .mp4）。
    private static func existingFiles(_ job: Job, in folder: URL) -> [URL]? {
        func find(_ exts: [String]) -> URL? {
            exts.map { folder.appendingPathComponent("\(job.name).\($0)") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        let image = find(["jpg", "png", "gif", "webp", "avif", "heic"])
        switch job.kind {
        case .image: return image.map { [$0] }
        case .video: return find(["mp4"]).map { [$0] }
        case .live:
            guard let image, let video = find(["mov", "mp4"]) else { return nil }
            return [image, video]
        }
    }

    private static func jobName(_ index: Int, digits: Int) -> String {
        let n = String(index + 1)
        return String(repeating: "0", count: digits - n.count) + n
    }

    /// 下载一份内容到临时目录；实况另外配成一对
    private static func run(_ job: Job, temp: URL, referer: String?) async -> Outcome {
        var out = Outcome(job: job)
        func download(_ urls: [URL], _ suffix: String) async -> URL? {
            do {
                return try await fetch(urls, to: temp.appendingPathExtension(suffix), referer: referer)
            } catch {
                out.errors.append(error)
                return nil
            }
        }
        let image = job.kind == .video ? nil : await download(job.item.imageURLs, "image")
        let video = job.kind == .image ? nil : await download(job.item.videoURLs, "mp4")
        if Task.isCancelled && job.kind == .live && (image == nil || video == nil) { return out }

        if job.kind == .live, let image, let video {
            let jpg = temp.appendingPathExtension("jpg"), mov = temp.appendingPathExtension("mov")
            do {
                try await LivePhotoMaker.make(image: image, video: video, jpg: jpg, mov: mov)
                out.livePaired = true
                out.staged = [(jpg, "jpg"), (mov, "mov")]
                return out
            } catch {
                DownloadErrorText.log("生成实况照片失败：\(error)")
                out.livePaired = false   // 退回存普通图片和 mp4
            }
        }
        if let image { out.staged.append((image, imageExt(image))) }
        if let video { out.staged.append((video, "mp4")) }
        return out
    }

    /// 只下载背景音乐，按实际格式定扩展名
    static func downloadMusic(info: VideoInfo, album: ImageAlbum, in dir: URL? = nil) async throws -> Result {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        var file = try await fetch(album.musicURLs, to: temp.appendingPathComponent("music"), referer: album.referer)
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
    private static func fetch(_ urls: [URL], to dest: URL, referer: String?) async throws -> URL {
        var lastError: Error = DownloadError(reason: DownloadErrorText.other)
        guard !urls.isEmpty else { throw lastError }
        for attempt in 1...maxAttempts {
            for url in urls {
                try Task.checkCancellation()
                var req = URLRequest(url: url)
                if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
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
