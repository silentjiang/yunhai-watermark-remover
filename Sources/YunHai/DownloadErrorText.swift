import Foundation
import os

/// 下载阶段的错误：界面只显示中文原因，原始英文错误写进系统日志。
/// 前缀（「下载失败：」「音频下载失败：」「视频下载失败：」）由 AppModel 统一加，只加一层。
struct DownloadError: LocalizedError {
    let reason: String
    init(reason: String) { self.reason = reason }
    var errorDescription: String? { "下载失败：\(reason)" }

    /// 从原始英文错误生成（会写日志）
    static func fromRaw(_ raw: String) -> DownloadError {
        DownloadErrorText.log(raw)
        return DownloadError(reason: DownloadErrorText.reason(raw: raw))
    }

    /// 从 HTTP 状态码生成
    static func fromHTTPStatus(_ code: Int, url: URL?) -> DownloadError {
        DownloadErrorText.log("HTTP \(code) \(url?.absoluteString ?? "")")
        return DownloadError(reason: DownloadErrorText.reason(httpStatus: code))
    }

    /// 从系统错误（URLSession / 文件操作）生成
    static func fromSystemError(_ error: Error) -> DownloadError {
        if let e = error as? DownloadError { return e }
        let ns = error as NSError
        DownloadErrorText.log("\(ns.domain) \(ns.code): \(ns.localizedDescription) \(ns.userInfo)")
        return DownloadError(reason: DownloadErrorText.reason(error: ns))
    }
}

enum DownloadErrorText {
    static let forbidden = "服务器拒绝了下载请求（403），可能是网站限制了你所在的地区或网络，请稍后重试或换个网络"
    static let notFound = "视频不存在或已被删除"
    static let tooMany = "请求太频繁（429），请稍后再试"
    static func server(_ code: Int) -> String { "服务器暂时无法提供下载（\(code)），请稍后重试" }
    static let network = "网络连接失败，请检查网络"
    static let login = "该视频需要登录或会员才能下载"
    static let write = "无法写入下载文件夹，请检查空间和权限"
    static let other = "下载出错，请稍后重试"

    private static let logger = Logger(subsystem: "io.github.yunhai.app", category: "download")

    static func log(_ raw: String) {
        logger.error("下载失败原始错误：\(raw, privacy: .public)")
    }

    /// 标准的 4xx 状态码（不在这里、也不是 5xx 的都算非标准）
    private static let standard4xx: Set<Int> = Set(400...418).union([421, 422, 423, 424, 425, 426, 428, 429, 431, 451])

    static func reason(httpStatus code: Int) -> String {
        switch code {
        case 403: return forbidden
        case 404, 410: return notFound
        case 429: return tooMany
        case 401, 402, 407: return login
        case 500...599: return server(code)
        default:
            if standard4xx.contains(code) || (200...399).contains(code) { return other }
            return server(code)     // 非标准状态码，如 999
        }
    }

    /// 从 yt-dlp 等输出的英文错误文字里提取 HTTP 状态码
    static func httpStatus(in text: String) -> Int? {
        let patterns = [#"HTTP Error (\d{3})"#, #"HTTP (\d{3})\b"#, #"status code:? ?(\d{3})"#, #"\bstatus (\d{3})\b"#]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
               let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(m.range(at: 1), in: text), let code = Int(text[r]) {
                return code
            }
        }
        return nil
    }

    /// yt-dlp 的 stderr（可能多行）→ 中文原因
    static func reason(raw: String) -> String {
        let lines = raw.split(separator: "\n").map(String.init)
        let err = lines.last { $0.contains("ERROR") } ?? lines.last ?? raw
        let lower = err.lowercased()
        func has(_ keys: String...) -> Bool { keys.contains { lower.contains($0) } }

        // 磁盘 / 权限（最明确，放最前）
        if has("no space left", "errno 28", "permission denied", "errno 13", "read-only file system",
               "unable to open for writing", "unable to write", "disk full") {
            return write
        }
        if let code = httpStatus(in: err) { return reason(httpStatus: code) }
        if has("private", "login", "log in", "sign in", "cookies", "premium", "members only",
               "members-only", "subscriber", "会员", "登录") {
            return login
        }
        if has("timed out", "timeout", "connection", "unable to download webpage", "urlopen error",
               "network is unreachable", "name resolution", "nodename nor servname", "getaddrinfo",
               "ssl", "remote end closed") {
            return network
        }
        // 「Requested format is not available」是格式问题，不是视频被删
        if !has("format is not available"),
           has("not available", "removed", "does not exist", "no longer available", "deleted") {
            return notFound
        }
        return other
    }

    /// 系统错误（NSURLError / Cocoa 文件错误 / POSIX）→ 中文原因
    static func reason(error ns: NSError) -> String {
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                 NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet,
                 NSURLErrorInternationalRoamingOff, NSURLErrorDataNotAllowed, NSURLErrorSecureConnectionFailed,
                 NSURLErrorCannotLoadFromNetwork:
                return network
            case NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile, NSURLErrorCannotWriteToFile,
                 NSURLErrorCannotMoveFile, NSURLErrorNoPermissionsToReadFile:
                return write
            case NSURLErrorUserAuthenticationRequired:
                return login
            default:
                return other
            }
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileWriteOutOfSpaceError, NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError,
                 NSFileWriteUnknownError, NSFileWriteInvalidFileNameError, NSFileWriteFileExistsError,
                 NSFileNoSuchFileError:
                return write
            default:
                break
            }
            if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return reason(error: under) }
            return other
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch ns.code {
            case Int(ENOSPC), Int(EACCES), Int(EPERM), Int(EROFS), Int(EDQUOT): return write
            case Int(ETIMEDOUT), Int(ECONNREFUSED), Int(ECONNRESET), Int(ENETUNREACH), Int(EHOSTUNREACH):
                return network
            default: return other
            }
        }
        return reason(raw: ns.localizedDescription)
    }
}
