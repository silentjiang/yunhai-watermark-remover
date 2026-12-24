import Foundation
import AVFoundation
import ImageIO

/// 把一张图和一段视频做成「照片」App 能识别的实况照片：
/// 两个文件写入同一个标识（JPG 在苹果 MakerNote 里，MOV 在 QuickTime 元数据里），视频不转码。
enum LivePhotoMaker {
    static func make(image: URL, video: URL, jpg: URL, mov: URL) async throws {
        let id = UUID().uuidString
        do {
            try writeImage(from: image, to: jpg, id: id)
            try await writeMovie(from: video, to: mov, id: id)
        } catch {
            // 只留下完整的一对
            try? FileManager.default.removeItem(at: jpg)
            try? FileManager.default.removeItem(at: mov)
            throw error
        }
    }

    private static func writeImage(from source: URL, to dest: URL, id: String) throws {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw AppError("生成实况照片失败：无法读取图片。")
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyMakerAppleDictionary: ["17": id],   // 17 = 实况照片配对标识
        ]
        CGImageDestinationAddImageFromSource(out, src, 0, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw AppError("生成实况照片失败：无法写入图片。") }
    }

    private static func item(_ key: String, _ value: NSCopying & NSObjectProtocol, _ type: String) -> AVMetadataItem {
        let i = AVMutableMetadataItem()
        i.keySpace = .quickTimeMetadata
        i.key = key as NSString
        i.value = value
        i.dataType = type
        return i
    }

    private static func writeMovie(from source: URL, to dest: URL, id: String) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: dest, fileType: .mov)
        writer.metadata = [item("com.apple.quicktime.content.identifier", id as NSString,
                                kCMMetadataBaseDataType_UTF8 as String)]

        // 视频、音频原样搬过去
        var pairs: [Pair] = []
        for track in try await asset.load(.tracks) where track.mediaType == .video || track.mediaType == .audio {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil,
                                           sourceFormatHint: try await track.load(.formatDescriptions).first)
            input.expectsMediaDataInRealTime = false
            if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
            guard reader.canAdd(output), writer.canAdd(input) else { throw AppError("生成实况照片失败：不支持的视频格式。") }
            reader.add(output)
            writer.add(input)
            pairs.append(Pair(output: output, input: input, writer: writer))
        }

        // 标记封面时刻的定时元数据轨道
        let stillKey = "com.apple.quicktime.still-image-time"
        let int8 = kCMMetadataBaseDataType_SInt8 as String
        let spec: [CFString: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/" + stillKey,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: int8,
        ]
        var desc: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &desc)
        let metaInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metaInput)
        guard writer.canAdd(metaInput) else { throw AppError("生成实况照片失败：无法写入元数据。") }
        writer.add(metaInput)

        guard reader.startReading() else { throw reader.error ?? AppError("生成实况照片失败：无法读取视频。") }
        guard writer.startWriting() else { throw writer.error ?? AppError("生成实况照片失败：无法写入视频。") }
        writer.startSession(atSourceTime: .zero)
        let middle = CMTimeMultiplyByFloat64(duration, multiplier: 0.5)
        adaptor.append(AVTimedMetadataGroup(items: [item(stillKey, 0 as NSNumber, int8)],
                                            timeRange: CMTimeRange(start: middle, duration: CMTime(value: 1, timescale: 30))))
        metaInput.markAsFinished()

        await withTaskGroup(of: Void.self) { group in
            for p in pairs { group.addTask { await p.copy() } }
        }
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? AppError("生成实况照片失败：视频没有读完。")
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? AppError("生成实况照片失败：视频没有写完。") }
    }

    private final class Pair: @unchecked Sendable {
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        let writer: AVAssetWriter
        init(output: AVAssetReaderTrackOutput, input: AVAssetWriterInput, writer: AVAssetWriter) {
            self.output = output; self.input = input; self.writer = writer
        }

        func copy() async {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                var done = false
                input.requestMediaDataWhenReady(on: DispatchQueue(label: "yunhai.livephoto")) { [self] in
                    while !done && input.isReadyForMoreMediaData {
                        if writer.status == .writing, let s = output.copyNextSampleBuffer(), input.append(s) { continue }
                        done = true
                        input.markAsFinished()
                        c.resume()
                    }
                }
            }
        }
    }
}
