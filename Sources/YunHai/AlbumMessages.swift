import Foundation

/// 图集下载的提示文字（下载前的实况提示、完成后的结果）
enum AlbumMessages {
    static let deniedHint = "没有「照片」的添加权限，实况照片已保存在文件夹里。可在 系统设置 → 隐私与安全性 → 照片 中允许「云海去水印」。"

    /// 下载前「检测到实况照片」的说明。live：实况张数；others：其余项数
    static func confirm(live: Int, others: Int, autoSave: Bool, access: PhotosSaver.Access, path: String) -> String {
        let head = "这次要下载的内容里有 \(live) 张实况照片"
        guard autoSave else {
            return head + "。自动存入「照片」已在设置中关闭，实况照片会以 .jpg + .mov 保存到下载文件夹，可一起拖进「照片」变成实况照片。"
        }
        if access == .denied {
            return head + "。「云海去水印」没有「照片」的添加权限，实况照片会以 .jpg + .mov 保存到下载文件夹。"
                + "可在 系统设置 → 隐私与安全性 → 照片 中允许后再下载。"
        }
        return head + "，下载后会直接存入「照片」App，不会放在下载文件夹。"
            + (others > 0 ? "其余 \(others) 项会保存到：\(path)。" : "")
            + (access == .notAsked ? "\n\n第一次存入时，系统会询问是否允许「云海去水印」添加照片。" : "")
    }

    /// 「已存入「照片」k 张实况照片」「其余 m 个文件在文件夹」；没有存入「照片」的返回空
    static func photosLines(_ r: AlbumDownloader.Result) -> [String] {
        var lines: [String] = []
        if r.photosSaved > 0 {
            lines.append("已存入「照片」\(r.photosSaved) 张实况照片")
            if !r.files.isEmpty { lines.append("其余 \(r.files.count) 个文件在文件夹") }
        }
        return lines
    }

    /// 需要用户知道的问题和说明
    static func notes(_ r: AlbumDownloader.Result) -> [String] {
        var lines: [String] = []
        if r.photosDenied {
            lines.append(deniedHint)
        } else if r.photosFailed > 0 {
            lines.append("有 \(r.photosFailed) 张实况照片没能存入「照片」，已改为以 .jpg + .mov 保存在文件夹里")
        }
        if r.livePhotoCount > 0 {
            lines.append("文件夹里有 \(r.livePhotoCount) 组是实况照片：把同编号的 .jpg 和 .mov 两个一起选中，拖进「照片」就是一张实况")
        }
        if r.livePhotoFailed > 0 {
            lines.append("有 \(r.livePhotoFailed) 组没能做成实况照片，已存成普通的 .jpg 和 .mp4")
        }
        return lines
    }
}
