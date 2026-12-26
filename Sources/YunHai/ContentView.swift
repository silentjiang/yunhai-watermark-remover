import SwiftUI
import AppKit

struct ContentView: View {
    @StateObject private var model: AppModel
    @AppStorage(Prefs.qualityModeKey) private var qualityMode: QualityMode = .highest

    /// model 只在测试/预览时传入
    @MainActor init(model: AppModel? = nil) {
        _model = StateObject(wrappedValue: model ?? AppModel())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DownloadLocationRow()
                .disabled(model.isDownloading)
            Divider()

            // 宽度够就放一行；窗口窄时画质选择器换到下一行，文字不省略
            ViewThatFits(in: .horizontal) {
                HStack {
                    inputTitle
                    Spacer(minLength: 8)
                    qualityPicker
                }
                VStack(alignment: .leading, spacing: 8) {
                    inputTitle
                    qualityPicker
                }
            }

            TextEditor(text: $model.inputText)
                .font(.body)
                .frame(minHeight: 80, maxHeight: 120)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))

            HStack(spacing: 12) {
                Button("从剪贴板粘贴") { model.pasteFromClipboard() }
                    .disabled(model.isBusy)

                Button {
                    model.parse()
                } label: {
                    Label("解析", systemImage: "magnifyingglass")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.isBusy || model.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()
                if model.isBusy {
                    ProgressView().controlSize(.small)
                    Button("取消") { model.cancel() }
                }
            }

            if !model.errorText.isEmpty {
                Text(model.errorText)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.statusText.isEmpty {
                Text(model.statusText)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let info = model.info {
                Divider()
                HStack(alignment: .top, spacing: 14) {
                    AsyncImage(url: info.coverURL) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFit()
                        default:
                            Rectangle().fill(Color.secondary.opacity(0.15))
                                .overlay(Image(systemName: "film").foregroundStyle(.secondary))
                        }
                    }
                    .frame(width: 120, height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    VStack(alignment: .leading, spacing: 8) {
                        Text(info.platform.rawValue)
                            .font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                        Text(info.title.isEmpty ? "（无描述）" : info.title).font(.body).lineLimit(4).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if let album = info.album {
                            Text(album.summary).font(.callout).foregroundStyle(.secondary)
                        } else if let c = info.best(qualityMode) {
                            Text("画质：\(c.resolutionText)\(codecText(c))（\(qualityMode.title)）")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Text("\(info.album == nil ? "视频" : "作品") ID：\(info.id)").font(.caption).foregroundStyle(.secondary)

                        // 三个下载按钮：放得下就一行，否则分两行，文字不省略
                        if let album = info.album {
                            ViewThatFits(in: .horizontal) {
                                HStack { albumButton; albumPickButton(album); albumAudioButton(album) }
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack { albumButton; albumPickButton(album) }
                                    albumAudioButton(album)
                                }
                            }
                        } else {
                            ViewThatFits(in: .horizontal) {
                                HStack { videoButton; bothButton; audioButton }
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack { videoButton; bothButton }
                                    audioButton
                                }
                            }
                        }
                        if model.isDownloading || model.savedFile != nil || model.photosSaved > 0 {
                            ProgressView(value: model.progress)
                            HStack {
                                Text(String(format: "%.0f%%", model.progress * 100))
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if model.photosSaved > 0 {
                                    Button("打开「照片」") { PhotosSaver.openPhotos() }
                                }
                                if model.savedFile != nil {
                                    Button("在访达中显示") { model.revealInFinder() }
                                }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Text(disclaimer)
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            Button("开源许可证与声明") { openLicenses() }
                .buttonStyle(.link)
                .font(.caption)
                .frame(maxWidth: .infinity)
        }
        .padding(18)
        .frame(minWidth: MainWindow.minWidth, maxWidth: MainWindow.maxWidth, minHeight: 520)
        .background(MainWindowConfigurator())
        .alert("解析失败", isPresented: $model.showParseFailedAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("来源无法解析，解析失败")
        }
    }

    private let disclaimer = "本软件为免费的开源工具，供个人学习与研究使用。\n使用者应遵守其所在国家或地区的法律法规，以及所下载内容来源平台的用户协议。下载内容的版权归原作者所有，未经权利人许可，请勿二次传播或用于其他用途。\n本软件按「现状」提供，不作任何明示或默示的保证。在适用法律允许的最大范围内，开发者不对使用本软件产生的任何直接或间接后果承担责任。使用本软件即表示你已阅读并同意本声明。"

    /// 在访达中打开 App 里的 licenses 文件夹（本项目许可证、免责声明、第三方组件声明）
    private func openLicenses() {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("licenses", isDirectory: true),
              FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.open(url)
    }

    private var inputTitle: some View {
        Text("粘贴分享文字或链接").font(.headline).fixedSize()
    }

    private var qualityPicker: some View {
        Picker("画质", selection: $qualityMode) {
            ForEach(QualityMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(model.isDownloading || model.info?.album != nil)   // 图集没有画质可选
    }

    private var albumButton: some View {
        Button {
            model.downloadAlbum()
        } label: {
            Label("下载全部", systemImage: "square.and.arrow.down.on.square")
        }
        .fixedSize()
        .disabled(model.isBusy)
    }

    /// 多于一项的图集才显示
    @ViewBuilder private func albumPickButton(_ album: ImageAlbum) -> some View {
        if album.items.count > 1 {
            Button {
                model.openAlbumPicker()
            } label: {
                Label("选择下载…", systemImage: "checklist")
            }
            .fixedSize()
            .disabled(model.isBusy)
        }
    }

    private func albumAudioButton(_ album: ImageAlbum) -> some View {
        Button {
            model.downloadAlbum(audioOnly: true)
        } label: {
            Label("仅下载音频", systemImage: "music.note")
        }
        .fixedSize()
        .disabled(model.isBusy || album.musicURLs.isEmpty)
    }

    private var videoButton: some View {
        Button {
            model.download()
        } label: {
            Label("下载视频", systemImage: "arrow.down.circle")
        }
        .fixedSize()
        .disabled(model.isBusy)
    }

    private var bothButton: some View {
        Button {
            model.download(.both)
        } label: {
            Label("音视频同时下载", systemImage: "square.and.arrow.down.on.square")
        }
        .fixedSize()
        .disabled(model.isBusy)
    }

    private var audioButton: some View {
        Button {
            model.download(.audio)
        } label: {
            Label("仅下载音频", systemImage: "music.note")
        }
        .fixedSize()
        .disabled(model.isBusy)
    }

    private func codecText(_ c: VideoCandidate) -> String {
        switch c.isH264 {
        case .some(true): return " · H.264"
        case .some(false): return " · H.265"
        case .none: return ""
        }
    }
}
