import AppKit
import Photos

enum LivePhotoSaveOutcome {
    case saved
    case denied            // 没有「照片」的添加权限（用户拒绝或系统限制）
    case failed(Error)
}

/// 存实况照片的地方；命令行测试用假的代替，不碰「照片」图库
protocol LivePhotoStore: Sendable {
    func save(jpg: URL, mov: URL) async -> LivePhotoSaveOutcome
}

/// 把配好对的 jpg + mov 存进系统「照片」，只申请「添加」权限，不读取图库
struct PhotosSaver: LivePhotoStore {
    enum Access { case allowed, notAsked, denied }

    /// 当前权限，只查询、不弹框
    static var access: Access {
        // Info.plist 没有用途说明时（例如直接运行编译出来的程序），申请权限会让程序崩溃
        guard Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil else { return .denied }
        return access(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    }

    private static func access(_ status: PHAuthorizationStatus) -> Access {
        switch status {
        case .authorized, .limited: return .allowed
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    func save(jpg: URL, mov: URL) async -> LivePhotoSaveOutcome {
        var access = Self.access
        if access == .notAsked {
            access = Self.access(await PHPhotoLibrary.requestAuthorization(for: .addOnly))
        }
        guard access == .allowed else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: jpg, options: nil)
                request.addResource(with: .pairedVideo, fileURL: mov, options: nil)
            }
            return .saved
        } catch {
            return .failed(error)
        }
    }

    @MainActor static func openPhotos() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }
}
