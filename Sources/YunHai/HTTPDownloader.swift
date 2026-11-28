import Foundation

/// 基于 URLSession 的带进度下载
final class HTTPDownloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<URL, Error>?
    private var progress: (@Sendable (Double) -> Void)?
    private var destination: URL!
    private var session: URLSession?

    static func download(_ request: URLRequest, to dest: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let d = HTTPDownloader()
        return try await d.run(request, to: dest, progress: progress)
    }

    private func run(_ request: URLRequest, to dest: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        self.progress = progress
        self.destination = dest
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
                self.continuation = c
                session.downloadTask(with: request).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let c = continuation else { return }
        continuation = nil
        c.resume(with: result)
        session?.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            progress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(DownloadError.fromHTTPStatus(http.statusCode, url: downloadTask.originalRequest?.url)))
            return
        }
        if let type = (downloadTask.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
           type.contains("text/html") || type.contains("application/json") {
            finish(.failure(DownloadError.fromRaw("服务器返回的不是视频文件（Content-Type: \(type)）")))
            return
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int) ?? 0
        if size < 1024 {
            finish(.failure(DownloadError.fromRaw("下载到的文件过小（\(size) 字节），可能链接已失效")))
            return
        }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(DownloadError.fromSystemError(error)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let ns = error as NSError
            if ns.code == NSURLErrorCancelled {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(DownloadError.fromSystemError(error)))
            }
        }
    }
}
