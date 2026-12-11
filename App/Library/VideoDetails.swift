import AVFoundation
import Photos

/// 长按菜单「详细信息」里，要打开视频才知道的那几项：编码、帧率、码率、音轨。
struct VideoTechInfo: Sendable {
    var videoCodec: String?
    var frameRate: Double?
    /// 整个文件的平均码率（比特/秒）
    var bitRate: Double?
    var audioCodec: String?
    var audioTracks = 0
    /// 相册里的视频只在 iCloud 上，本机读不了
    var onlyInCloud = false

    static func load(for item: VideoItem) async -> VideoTechInfo {
        switch item.source {
        case .file(let url):
            return await read(AVURLAsset(url: url), item: item)
        case .photo(let localIdentifier):
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
                return VideoTechInfo()
            }
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .highQualityFormat
            let avAsset: AVAsset? = await withCheckedContinuation { continuation in
                let once = ResumeOnce()
                PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                    guard once.claim() else { return }
                    continuation.resume(returning: avAsset)
                }
            }
            guard let avAsset else { return VideoTechInfo(onlyInCloud: true) }
            return await read(avAsset, item: item)
        }
    }

    private static func read(_ asset: AVAsset, item: VideoItem) async -> VideoTechInfo {
        var info = VideoTechInfo()
        if let video = try? await asset.loadTracks(withMediaType: .video).first {
            if let loaded = try? await video.load(.formatDescriptions, .nominalFrameRate) {
                info.videoCodec = loaded.0.first.map { codecName(CMFormatDescriptionGetMediaSubType($0)) }
                if loaded.1 > 0 { info.frameRate = Double(loaded.1) }
            }
        }
        if let audio = try? await asset.loadTracks(withMediaType: .audio) {
            info.audioTracks = audio.count
            if let first = audio.first, let descriptions = try? await first.load(.formatDescriptions) {
                info.audioCodec = descriptions.first.map { codecName(CMFormatDescriptionGetMediaSubType($0)) }
            }
        }
        if item.fileSize > 0, item.duration > 0 {
            info.bitRate = Double(item.fileSize) * 8 / item.duration
        }
        return info
    }

    /// 四个字母的编码代号换成常见的叫法
    private static func codecName(_ code: FourCharCode) -> String {
        let known: [FourCharCode: String] = [
            kCMVideoCodecType_H264: "H.264",
            kCMVideoCodecType_HEVC: "HEVC（H.265）",
            kCMVideoCodecType_HEVCWithAlpha: "HEVC（H.265）",
            kCMVideoCodecType_MPEG4Video: "MPEG-4",
            kCMVideoCodecType_AppleProRes422: "ProRes 422",
            kCMVideoCodecType_AppleProRes4444: "ProRes 4444",
            kAudioFormatMPEG4AAC: "AAC",
            kAudioFormatMPEG4AAC_HE: "HE-AAC",
            kAudioFormatAppleLossless: "ALAC",
            kAudioFormatAC3: "AC-3",
            kAudioFormatEnhancedAC3: "E-AC-3",
            kAudioFormatMPEGLayer3: "MP3",
            kAudioFormatOpus: "Opus",
            kAudioFormatLinearPCM: "PCM",
        ]
        if let name = known[code] { return name }
        let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
        let text = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
        return text.isEmpty ? "未知" : text
    }
}
