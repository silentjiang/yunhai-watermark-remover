import Foundation
import AVFoundation

/// 用 AVFoundation 把视频里的音轨导出为 .m4a（AAC），不依赖 ffmpeg
enum AudioExtractor {
    static func extractAudio(from video: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: video)
        let audioTracks: [AVAssetTrack]
        let duration: CMTime
        do {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            duration = try await asset.load(.duration)
        } catch {
            throw AppError("无法读取下载的视频：\(error.localizedDescription)")
        }
        guard let track = audioTracks.first else {
            throw AppError("这个视频没有音轨，无法提取音频。")
        }

        // 只放音轨的组合，这样 Passthrough 也能直接存成 m4a
        let composition = AVMutableComposition()
        guard let compTrack = composition.addMutableTrack(withMediaType: .audio,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AppError("提取音频失败：无法创建音轨。")
        }
        do {
            try compTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        } catch {
            throw AppError("提取音频失败：\(error.localizedDescription)")
        }

        var lastError: Error = AppError("系统不支持把这个音轨导出为 m4a。")
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] {
            try Task.checkCancellation()
            guard let session = AVAssetExportSession(asset: composition, presetName: preset),
                  session.supportedFileTypes.contains(.m4a) else { continue }
            try? FileManager.default.removeItem(at: output)
            session.outputURL = output
            session.outputFileType = .m4a
            do {
                try await export(session)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                try? FileManager.default.removeItem(at: output)
            }
        }
        throw AppError("提取音频失败：\(lastError.localizedDescription)")
    }

    private static func export(_ session: AVAssetExportSession) async throws {
        let box = SessionBox(session)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                session.exportAsynchronously {
                    switch box.session.status {
                    case .completed: c.resume()
                    case .cancelled: c.resume(throwing: CancellationError())
                    default: c.resume(throwing: box.session.error ?? AppError("导出失败（未知原因）"))
                    }
                }
            }
        } onCancel: {
            box.session.cancelExport()
        }
    }
}

private final class SessionBox: @unchecked Sendable {
    let session: AVAssetExportSession
    init(_ s: AVAssetExportSession) { session = s }
}
