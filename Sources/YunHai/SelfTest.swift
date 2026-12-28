import AppKit

/// 命令行测试入口：YunHai --selftest <链接> <输出文件夹> [--items 1,3] [--fake-photos ok]
/// --items：只下载这些编号（从 1 开始），并试着加载全部缩略图；不下载背景音乐。
/// --fake-photos ok|denied|fail|mixed：用假的「照片」测试实况的存放逻辑；不写时等于关闭自动存入。
/// 任何情况下都不碰系统「照片」图库。
/// 不显示任何窗口，用临时网页会话；抖音只下载图集（视频作品只解析不下载）；快手、X、Instagram 解析并下载。
enum SelfTest {
    static func arguments() -> (link: String, out: String, items: String?)? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--selftest"), a.count > i + 2 else { return nil }
        var items: String?
        if let j = a.firstIndex(of: "--items") { items = a.count > j + 1 ? a[j + 1] : "" }
        return (a[i + 1], a[i + 2], items)
    }

    @MainActor static func run(link: String, out: String, items: String?) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        DouyinWebFetcher.headless = true
        Task { @MainActor in
            do {
                try await test(link: link, dir: URL(fileURLWithPath: out, isDirectory: true), items: items)
                exit(0)
            } catch {
                print("失败：\(error.localizedDescription)")
                exit(1)
            }
        }
        app.run()
        exit(0)
    }

    @MainActor private static func test(link: String, dir: URL, items: String?) async throws {
        let start = Date()
        if let url = LinkParser.firstURL(in: link), Platform.detect(url) == .kuaishou {
            try await testKuaishou(url, dir: dir, start: start)
            return
        }
        if let url = LinkParser.firstURL(in: link), let p = Platform.detect(url), p == .x || p == .instagram {
            try await testSocial(url, platform: p, dir: dir, start: start)
            return
        }
        guard let url = LinkParser.firstURL(in: link), Platform.detect(url) == .douyin else {
            throw AppError("不是抖音链接")
        }
        let info = try await DouyinService.fetchInfo(url: url) {}
        print("ID \(info.id)，解析用时 \(Int(Date().timeIntervalSince(start))) 秒")
        print("描述：\(info.title)")
        guard let album = info.album else {
            print("普通视频，\(info.candidates.count) 个画质（不下载）")
            return
        }
        print("\(album.summary)，背景音乐：\(album.musicURLs.isEmpty ? "无" : "有")")
        let used = album.items.flatMap { $0.imageURLs + $0.videoURLs }
        print("用到的地址里带水印的：\(used.filter(DouyinService.isWatermarked).count) 个（共 \(used.count) 个）")
        var only: Set<Int>?
        if let items {
            let numbers = items.split(separator: ",").map { Int($0) ?? 0 }
            guard !numbers.isEmpty, numbers.allSatisfy({ (1...album.items.count).contains($0) }) else {
                throw AppError("--items 要写 1 到 \(album.items.count) 之间的编号，用逗号隔开")
            }
            only = Set(numbers.map { $0 - 1 })
            for n in numbers { print("第 \(n) 项：\(album.items[n - 1].kindText)") }
            let thumbs = AlbumThumbnails()
            await thumbs.load(album)
            print("缩略图：加载 \(thumbs.images.count)/\(album.items.count)")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = CommandLine.arguments
        var store: LivePhotoStore?
        if let i = a.firstIndex(of: "--fake-photos"), a.count > i + 1 { store = FakePhotos(mode: a[i + 1]) }
        let r = try await AlbumDownloader.downloadAll(info: info, album: album, only: only, in: dir, livePhotos: store) { _, _ in }
        print("保存到：\(r.folder?.lastPathComponent ?? "（没有作品文件夹）")")
        for line in AlbumMessages.photosLines(r) + AlbumMessages.notes(r) { print("提示：\(line)") }
        printFiles(r.files)
        if !r.existing.isEmpty {
            print("已存在，跳过：")
            printFiles(r.existing)
        }
        print("成功 \(r.files.count)，已存在 \(r.existing.count)，失败 \(r.failedCount)，实况照片 \(r.livePhotoCount) 组，没做成 \(r.livePhotoFailed) 组")
        if only == nil, !album.musicURLs.isEmpty {
            let m = try await AlbumDownloader.downloadMusic(info: info, album: album, in: dir)
            print("背景音乐：")
            printFiles(m.files)
        }
        if r.failedCount > 0 { throw AppError("有 \(r.failedCount) 个文件下载失败") }
    }

    /// 假的「照片」：不保存任何东西，只检查收到的一对文件并按指定方式返回；mixed 为一张成功一张失败交替
    private final class FakePhotos: LivePhotoStore, @unchecked Sendable {
        let mode: String
        private var count = 0
        init(mode: String) { self.mode = mode }

        func save(jpg: URL, mov: URL) async -> LivePhotoSaveOutcome {
            count += 1   // AlbumDownloader 一次只存一张
            print("  假「照片」收到 \(jpg.path)、\(mov.lastPathComponent)，存在：\([jpg, mov].allSatisfy { FileManager.default.fileExists(atPath: $0.path) })")
            switch mode {
            case "ok": return .saved
            case "denied": return .denied
            case "mixed": return count % 2 == 1 ? .saved : .failed(AppError("测试用的失败"))
            default: return .failed(AppError("测试用的失败"))
            }
        }
    }

    private static func printFiles(_ files: [URL]) {
        for f in files {
            let size = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int) ?? 0
            print("  \(f.lastPathComponent)\t\(size)")
        }
    }

    /// 快手：解析，列出各清晰度，再按「最高画质」「优先 H.264」各下载一个（相同就只下一次）
    @MainActor private static func testKuaishou(_ url: URL, dir: URL, start: Date) async throws {
        let info = try await KuaishouService.fetchInfo(url: url)
        print("快手 ID \(info.id)，解析用时 \(Int(Date().timeIntervalSince(start))) 秒")
        print("标题：\(info.title)")
        print("封面：\(info.coverURL?.absoluteString.prefix(80) ?? "无")")
        for c in info.candidates {
            print("  \(c.label) \(c.resolutionText) H.264=\(c.isH264.map(String.init) ?? "未知") \(c.bitrate)kbps")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var done: Set<String> = []
        for mode in [QualityMode.highest, .preferH264] {
            guard let c = info.best(mode), case .urls(let urls) = c.source, !done.contains(c.label + c.resolutionText) else { continue }
            done.insert(c.label + c.resolutionText)
            let dest = dir.appendingPathComponent("\(mode.rawValue)-\(c.label).mp4")
            try? FileManager.default.removeItem(at: dest)
            _ = try await KuaishouService.download(urls: urls, to: dest) { _ in }
            let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0
            print("\(mode.title)：\(c.resolutionText) → \(dest.lastPathComponent)（\(size) 字节）")
        }
        print("文件名主体：\(info.fileBaseName)")
    }

    /// X / Instagram：解析；多图帖子下载全部，视频按「最高画质」「优先 H.264」各下载一个（相同就只下一次）
    @MainActor private static func testSocial(_ url: URL, platform: Platform, dir: URL, start: Date) async throws {
        let info = platform == .x ? try await XService.fetchInfo(url: url) : try await InstagramService.fetchInfo(url: url)
        print("\(platform.rawValue) ID \(info.id)，解析用时 \(Int(Date().timeIntervalSince(start))) 秒")
        print("描述：\(info.title)")
        print("文件名主体：\(info.fileBaseName)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let album = info.album {
            print(album.summary)
            for (i, item) in album.items.enumerated() {
                print("  第 \(i + 1) 项 \(item.kindText)：\((item.imageURLs + item.videoURLs).first?.absoluteString.prefix(100) ?? "")")
            }
            let thumbs = AlbumThumbnails()
            await thumbs.load(album)
            print("缩略图：加载 \(thumbs.images.count)/\(album.items.count)")
            let r = try await AlbumDownloader.downloadAll(info: info, album: album, in: dir) { _, _ in }
            print("保存到：\(r.folder?.lastPathComponent ?? "（单个文件）")")
            printFiles(r.files)
            print("成功 \(r.files.count)，已存在 \(r.existing.count)，失败 \(r.failedCount)")
            if r.failedCount > 0 { throw AppError("有 \(r.failedCount) 个文件下载失败：\(r.lastError?.reason ?? "")") }
            return
        }
        for c in info.candidates {
            print("  \(c.label) \(c.resolutionText) H.264=\(c.isH264.map(String.init) ?? "未知") \(c.bitrate / 1000)kbps")
        }
        var done: Set<String> = []
        for mode in [QualityMode.highest, .preferH264] {
            guard let c = info.best(mode) else { continue }
            let key = c.label + c.resolutionText
            guard !done.contains(key) else { print("\(mode.title)：和上面相同"); continue }
            done.insert(key)
            let dest = dir.appendingPathComponent("\(platform.rawValue)-\(mode.rawValue).mp4")
            try? FileManager.default.removeItem(at: dest)
            switch c.source {
            case .urls(let urls):
                _ = try await XService.download(urls: urls, to: dest) { _ in }
            case .ytdlpFormat(let spec):
                _ = try await TikTokService.download(info: info, formatID: spec,
                                                     formatArgs: ["-f", spec, "--merge-output-format", "mp4"],
                                                     to: dest) { _ in }
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0
            print("\(mode.title)：\(c.label) \(c.resolutionText) → \(dest.lastPathComponent)（\(size) 字节）")
        }
    }
}
