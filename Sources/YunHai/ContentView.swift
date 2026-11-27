import SwiftUI

struct ContentView: View {
    @StateObject private var model = AppModel()
    @AppStorage(Prefs.qualityModeKey) private var qualityMode: QualityMode = .highest

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DownloadLocationRow()
                .disabled(model.isDownloading)
            Divider()

            HStack {
                Text("粘贴抖音 / TikTok 分享文字或链接").font(.headline)
                Spacer()
                Picker("画质", selection: $qualityMode) {
                    ForEach(QualityMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(model.isDownloading)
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
                        if let c = info.best(qualityMode) {
                            Text("画质：\(c.resolutionText)\(codecText(c))（\(qualityMode.title)）")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Text("视频 ID：\(info.id)").font(.caption).foregroundStyle(.secondary)

                        HStack {
                            Button {
                                model.download()
                            } label: {
                                Label("下载视频", systemImage: "arrow.down.circle")
                            }
                            .disabled(model.isBusy)
                            Button {
                                model.download(.both)
                            } label: {
                                Label("音视频同时下载", systemImage: "square.and.arrow.down.on.square")
                            }
                            .disabled(model.isBusy)
                            Button {
                                model.download(.audio)
                            } label: {
                                Label("仅下载音频", systemImage: "music.note")
                            }
                            .disabled(model.isBusy)
                        }
                        if model.isDownloading || model.savedFile != nil {
                            ProgressView(value: model.progress)
                            HStack {
                                Text(String(format: "%.0f%%", model.progress * 100))
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if model.savedFile != nil {
                                    Button("在访达中显示") { model.revealInFinder() }
                                }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            Text("仅供个人使用，请尊重版权与平台条款，不得去水印后二次传播")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(18)
        .frame(minWidth: 640, minHeight: 460)
    }

    private func codecText(_ c: VideoCandidate) -> String {
        switch c.isH264 {
        case .some(true): return " · H.264"
        case .some(false): return " · H.265"
        case .none: return ""
        }
    }
}
