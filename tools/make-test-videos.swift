// 生成界面自动测试用的两段视频（在云端 Mac 上运行）：
//   swift tools/make-test-videos.swift <输出文件夹> [sparse]
// - landscape.mp4：横屏 640×360，2 分 55 秒
// - portrait.mp4：竖屏 360×640，2 分 50 秒
//   （都不到 3 分钟：首页「隐藏 3 分钟以内的」那项测试要用；再短的话，云端模拟器慢的时候边播边测的几项还没测完就放完了）
// - 带 sparse 参数时只生成 sparse.mp4：横屏 1280×720，2 分 55 秒，10 秒才一个关键帧（像用户从外面下载的片子），实测左右滑用
// 画面：每秒换一种底色，一条白色竖条每秒从左扫到右（拖动时能看出画面在变）。
import AVFoundation
import CoreGraphics
import Foundation

struct VideoSpec {
    let name: String
    let width: Int
    let height: Int
    let seconds: Int
    var keyFrameSeconds = 2
    var bitRate = 400_000
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}

let sparseOnly = CommandLine.arguments.dropFirst(2).contains("sparse")
let specs = sparseOnly
    ? [VideoSpec(name: "sparse", width: 1280, height: 720, seconds: 175, keyFrameSeconds: 10, bitRate: 3_000_000)]
    : [
        VideoSpec(name: "landscape", width: 640, height: 360, seconds: 175),
        VideoSpec(name: "portrait", width: 360, height: 640, seconds: 170),
    ]

let colors: [(CGFloat, CGFloat, CGFloat)] = [
    (0.85, 0.30, 0.10), (0.10, 0.45, 0.85), (0.20, 0.65, 0.30),
    (0.65, 0.20, 0.65), (0.85, 0.75, 0.10), (0.30, 0.30, 0.35),
]

func makeVideo(_ spec: VideoSpec, in folder: URL) throws -> URL {
    let url = folder.appendingPathComponent("\(spec.name).mp4")
    try? FileManager.default.removeItem(at: url)
    let fps: Int32 = 30
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: spec.width,
        AVVideoHeightKey: spec.height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: spec.bitRate,
            AVVideoMaxKeyFrameIntervalKey: spec.keyFrameSeconds * Int(fps),
            AVVideoMaxKeyFrameIntervalDurationKey: Double(spec.keyFrameSeconds),
            AVVideoAllowFrameReorderingKey: true,
        ],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: spec.width,
        kCVPixelBufferHeightKey as String: spec.height,
    ])
    guard writer.canAdd(input) else { throw Failure(description: "不能添加视频轨道") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? Failure(description: "开始写入失败") }
    writer.startSession(atSourceTime: .zero)
    guard let pool = adaptor.pixelBufferPool else { throw Failure(description: "没有像素缓冲池") }

    let space = CGColorSpaceCreateDeviceRGB()
    let width = CGFloat(spec.width)
    let height = CGFloat(spec.height)
    let barWidth = width / 12
    for frame in 0..<(spec.seconds * Int(fps)) {
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.002)
        }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        guard let buffer = created else { throw Failure(description: "创建像素缓冲失败") }
        CVPixelBufferLockBaseAddress(buffer, [])
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: spec.width,
            height: spec.height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else {
            throw Failure(description: "创建画布失败")
        }
        let color = colors[(frame / Int(fps)) % colors.count]
        context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let x = CGFloat(frame % Int(fps)) / CGFloat(fps) * (width - barWidth)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: x, y: 0, width: barWidth, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
            throw writer.error ?? Failure(description: "写入第 \(frame) 帧失败")
        }
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    guard writer.status == .completed else { throw writer.error ?? Failure(description: "收尾失败") }
    return url
}

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "test-media")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for spec in specs {
    let url = try makeVideo(spec, in: folder)
    let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    print("已生成 \(url.path)：\(spec.width)×\(spec.height)，\(spec.seconds) 秒，\(bytes / 1024) KB")
}
