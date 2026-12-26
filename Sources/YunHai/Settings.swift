import SwiftUI
import AppKit

/// 主窗口和设置窗口共用的设置（存在 UserDefaults 里）
enum Prefs {
    static let downloadPathKey = "downloadPath"
    static let qualityModeKey = "qualityMode"
    static let saveFullDescTxtKey = "saveFullDescTxt"
    static let playSuccessSoundKey = "playSuccessSound"
    static let saveLiveToPhotosKey = "saveLiveToPhotos"

    static var defaultDirectory: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        return downloads.appendingPathComponent("云海去水印", isDirectory: true)
    }

    /// 当前下载文件夹（没有自定义时用默认）
    static func directory(from stored: String) -> URL {
        stored.isEmpty ? defaultDirectory : URL(fileURLWithPath: stored, isDirectory: true)
    }

    static var downloadDirectory: URL {
        directory(from: UserDefaults.standard.string(forKey: downloadPathKey) ?? "")
    }

    static var qualityMode: QualityMode {
        QualityMode(rawValue: UserDefaults.standard.string(forKey: qualityModeKey) ?? "") ?? .highest
    }

    static var saveFullDescTxt: Bool {
        UserDefaults.standard.object(forKey: saveFullDescTxtKey) as? Bool ?? true
    }

    /// 下载成功时播放提示音（默认打开）
    static var playSuccessSound: Bool {
        UserDefaults.standard.object(forKey: playSuccessSoundKey) as? Bool ?? true
    }

    /// 实况图自动存入「照片」（默认打开）
    static var saveLiveToPhotos: Bool {
        UserDefaults.standard.object(forKey: saveLiveToPhotosKey) as? Bool ?? true
    }

    static func displayPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// 「保存到：路径  [更改…] [打开] [恢复默认]」
struct DownloadLocationRow: View {
    @AppStorage(Prefs.downloadPathKey) private var downloadPath = ""
    var showLabel = true

    private var dir: URL { Prefs.directory(from: downloadPath) }

    var body: some View {
        HStack(spacing: 8) {
            if showLabel { Text("保存到：").foregroundStyle(.secondary) }
            Image(systemName: "folder").foregroundStyle(.secondary)
            Text(Prefs.displayPath(dir))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(dir.path)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("更改…") { choose() }
            Button("打开") { open() }
            Button("恢复默认") { downloadPath = "" }
                .disabled(downloadPath.isEmpty)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择下载文件的保存位置"
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        panel.directoryURL = dir
        if panel.runModal() == .OK, let url = panel.url {
            downloadPath = url.standardizedFileURL.path
        }
    }

    private func open() {
        do {
            let d = try FileNaming.outputDirectory()
            NSWorkspace.shared.open(d)
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开下载文件夹"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}

/// 菜单「云海去水印 → 设置…」（⌘,）
struct SettingsView: View {
    @AppStorage(Prefs.qualityModeKey) private var qualityMode: QualityMode = .highest
    @AppStorage(Prefs.saveFullDescTxtKey) private var saveFullDescTxt = true
    @AppStorage(Prefs.playSuccessSoundKey) private var playSuccessSound = true
    @AppStorage(Prefs.saveLiveToPhotosKey) private var saveLiveToPhotos = true

    var body: some View {
        Form {
            Section("下载位置") {
                DownloadLocationRow(showLabel: false)
                Text("文件夹不存在时会在下载时自动创建。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("画质") {
                Picker("画质", selection: $qualityMode) {
                    ForEach(QualityMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text("「最高画质」按 宽×高、再按码率选最大；「优先 H.264」只在 H.264 里选，没有时退回最高画质。「仅下载音频」也用这个设置。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("文件名") {
                Toggle("截断时另存完整描述 .txt", isOn: $saveFullDescTxt)
                Text("描述太长、文件名放不下时，在同一文件夹另存一个同名 .txt，里面是完整描述。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("实况图") {
                Toggle("实况图自动存入「照片」", isOn: $saveLiveToPhotos)
                Text("抖音图集里的实况图直接存进「照片」App，不在下载文件夹留文件。关闭后，或没有「照片」的添加权限时，以 .jpg + .mov 存在下载文件夹。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("提示音") {
                Toggle("下载成功时播放提示音", isOn: $playSuccessSound)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}
