// 生成首页截图用的「演示视频」（在云端 Mac 上运行，只给界面截图用，不进安装包）：
//   swift tools/make-demo-videos.swift <输出文件夹>
// 每段是一幅简单的风景：天空渐变 + 慢慢移动的太阳 / 月亮 + 山的剪影。每秒一帧，文件很小。
// 时长、分辨率、横竖屏各不相同，让首页截图更像真实使用时的样子。
import AVFoundation
import CoreGraphics
import Foundation

struct DemoSpec {
    let name: String
    let width: Int
    let height: Int
    let seconds: Int
    let top: (CGFloat, CGFloat, CGFloat)
    let bottom: (CGFloat, CGFloat, CGFloat)
    let orb: (CGFloat, CGFloat, CGFloat)
    let hill: (CGFloat, CGFloat, CGFloat)
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}

let specs = [
    DemoSpec(name: "海边日落", width: 1920, height: 1080, seconds: 754,
             top: (0.98, 0.55, 0.25), bottom: (0.42, 0.13, 0.32), orb: (1.0, 0.86, 0.55), hill: (0.16, 0.05, 0.12)),
    DemoSpec(name: "城市夜景 延时", width: 1280, height: 720, seconds: 2710,
             top: (0.05, 0.07, 0.20), bottom: (0.30, 0.16, 0.42), orb: (0.92, 0.93, 1.0), hill: (0.03, 0.03, 0.08)),
    DemoSpec(name: "雪山徒步 Vlog", width: 3840, height: 2160, seconds: 38,
             top: (0.42, 0.66, 0.92), bottom: (0.88, 0.93, 0.98), orb: (1.0, 0.98, 0.88), hill: (0.30, 0.38, 0.50)),
    DemoSpec(name: "猫咪日常", width: 1080, height: 1920, seconds: 201,
             top: (1.0, 0.80, 0.66), bottom: (0.93, 0.52, 0.60), orb: (1.0, 0.95, 0.85), hill: (0.55, 0.25, 0.32)),
    DemoSpec(name: "露营第三天", width: 1280, height: 720, seconds: 1445,
             top: (0.12, 0.42, 0.45), bottom: (0.05, 0.16, 0.14), orb: (0.98, 0.84, 0.50), hill: (0.02, 0.08, 0.06)),
    DemoSpec(name: "演唱会现场", width: 1920, height: 1080, seconds: 527,
             top: (0.75, 0.15, 0.55), bottom: (0.14, 0.08, 0.40), orb: (0.65, 0.90, 1.0), hill: (0.05, 0.02, 0.10)),
    DemoSpec(name: "电影之夜 正片", width: 1920, height: 1080, seconds: 6723,
             top: (0.35, 0.05, 0.06), bottom: (0.04, 0.02, 0.03), orb: (0.98, 0.70, 0.40), hill: (0.01, 0.0, 0.0)),
    DemoSpec(name: "老家院子", width: 1280, height: 720, seconds: 372,
             top: (0.96, 0.78, 0.40), bottom: (0.55, 0.32, 0.16), orb: (1.0, 0.95, 0.75), hill: (0.25, 0.14, 0.07)),
]

func makeVideo(_ spec: DemoSpec, in folder: URL) throws -> URL {
    let url = folder.appendingPathComponent("\(spec.name).mp4")
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: spec.width,
        AVVideoHeightKey: spec.height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 200_000,
            AVVideoMaxKeyFrameIntervalKey: 10,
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
    let gradient = CGGradient(
        colorsSpace: space,
        colors: [
            CGColor(red: spec.bottom.0, green: spec.bottom.1, blue: spec.bottom.2, alpha: 1),
            CGColor(red: spec.top.0, green: spec.top.1, blue: spec.top.2, alpha: 1),
        ] as CFArray,
        locations: [0, 1]
    )!
    let unit = min(width, height)
    // 山的剪影（CG 坐标原点在左下角）
    let hill = CGMutablePath()
    hill.move(to: CGPoint(x: 0, y: 0))
    hill.addLine(to: CGPoint(x: 0, y: height * 0.22))
    hill.addLine(to: CGPoint(x: width * 0.18, y: height * 0.34))
    hill.addLine(to: CGPoint(x: width * 0.33, y: height * 0.24))
    hill.addLine(to: CGPoint(x: width * 0.52, y: height * 0.40))
    hill.addLine(to: CGPoint(x: width * 0.70, y: height * 0.27))
    hill.addLine(to: CGPoint(x: width * 0.86, y: height * 0.33))
    hill.addLine(to: CGPoint(x: width, y: height * 0.25))
    hill.addLine(to: CGPoint(x: width, y: 0))
    hill.closeSubpath()

    for frame in 0..<spec.seconds {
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
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        let t = CGFloat(frame) / CGFloat(max(spec.seconds - 1, 1))
        let radius = unit * 0.11
        let center = CGPoint(x: width * (0.25 + 0.5 * t), y: height * (0.62 - 0.12 * sin(t * .pi)))
        context.setFillColor(red: spec.orb.0, green: spec.orb.1, blue: spec.orb.2, alpha: 0.25)
        context.fillEllipse(in: CGRect(x: center.x - radius * 1.8, y: center.y - radius * 1.8, width: radius * 3.6, height: radius * 3.6))
        context.setFillColor(red: spec.orb.0, green: spec.orb.1, blue: spec.orb.2, alpha: 1)
        context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.addPath(hill)
        context.setFillColor(red: spec.hill.0, green: spec.hill.1, blue: spec.hill.2, alpha: 1)
        context.fillPath()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 1)) else {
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

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "demo-media")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for spec in specs {
    let url = try makeVideo(spec, in: folder)
    let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    print("已生成 \(url.path)：\(spec.width)×\(spec.height)，\(spec.seconds) 秒，\(bytes / 1024) KB")
}
