import AppKit

/// 命令行测试入口：YunHai --selftest <链接> <输出文件夹> [--items 1,3]
/// --items：只下载这些编号（从 1 开始），并试着加载全部缩略图；不下载背景音乐。
/// 不显示任何窗口，用临时网页会话；目前只下载抖音图集，视频作品只解析不下载。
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
        let r = try await AlbumDownloader.downloadAll(info: info, album: album, only: only, in: dir) { _, _ in }
        print("保存到：\(r.folder?.lastPathComponent ?? "（单个文件）")")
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

    private static func printFiles(_ files: [URL]) {
        for f in files {
            let size = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int) ?? 0
            print("  \(f.lastPathComponent)\t\(size)")
        }
    }
}
