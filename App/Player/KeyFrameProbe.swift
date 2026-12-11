import AVFoundation

/// 量视频的关键帧间隔（1.1.2）：打开视频后在后台读前 60 秒的样本，不解码，只看哪些是关键帧，
/// 估出来的间隔交给 ScrubDriver 定「精确帧 / 关键帧」的门槛（算法在 Core 的 `KeyFrameInterval`）。
///
/// 只读本机上的文件：iCloud 上还没下载的相册视频、流媒体读不了（也不为它联网），返回 nil，按 5 秒估。
/// 写法同拖动实验 `tools/scrub-lab.swift`（`lab/scrub` 分支）的 `structure(of:)`。
enum KeyFrameProbe {
    static func interval(of asset: AVAsset) async -> Double? {
        guard let urlAsset = asset as? AVURLAsset, urlAsset.url.isFileURL else { return nil }
        // 读文件要零点几秒，放到后台，不占主线程
        return await Task.detached(priority: .utility) {
            await KeyFrameProbe.read(urlAsset)
        }.value
    }

    private static func read(_ asset: AVURLAsset) async -> Double? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let duration = try? await asset.load(.duration)
        else { return nil }
        let seconds = duration.seconds
        let span = min(KeyFrameInterval.probeDuration, seconds.isFinite && seconds > 0 ? seconds : KeyFrameInterval.probeDuration)
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        // outputSettings 为 nil：原样读出压缩的样本，不解码，很快
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: span, preferredTimescale: 600))
        guard reader.startReading() else { return nil }

        var syncTimes: [Double] = []
        var readEnd = 0.0
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite else { continue }
            readEnd = max(readEnd, time)
            if isSync(sample) {
                syncTimes.append(time)
                // 关键帧密的视频读到这么多个就够了，不用读满 60 秒
                if syncTimes.count >= KeyFrameInterval.enoughKeyFrames { break }
            }
        }
        let finished = reader.status == .completed
        if reader.status == .reading {
            reader.cancelReading()
        } else if !finished {
            return nil
        }
        // 读完了：读到的位置就是读的范围的终点；提前停下：读到的最后一个样本
        return KeyFrameInterval.estimate(syncTimes: syncTimes, readEnd: finished ? span : readEnd)
    }

    /// 样本附带的属性里没有「不是关键帧」（kCMSampleAttachmentKey_NotSync）就是关键帧。
    private static func isSync(_ sample: CMSampleBuffer) -> Bool {
        guard let raw = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) else { return true }
        let attachments = raw as NSArray
        guard let first = attachments.firstObject as? NSDictionary else { return true }
        return !((first.object(forKey: kCMSampleAttachmentKey_NotSync) as? Bool) ?? false)
    }
}
