// 首页标题「Nyx」的字体方案预览（在云端 Mac 上运行）：
//   swift tools/font-previews.swift <输出文件夹>
// 用的都是 iPhone / iPad 系统自带的字体（Mac 上也有同样的），不用往安装包里加字体文件。
// 每个方案画一张首页顶部的样子（夜空背景 + 标题 + 排序按钮），再把所有方案拼成一张总览图。
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Option {
    let letter: String
    let label: String
    let font: String
}

let options = [
    Option(letter: "A", label: "Didot 粗体：杂志封面感，利落优雅", font: "Didot-Bold"),
    Option(letter: "B", label: "Bodoni 斜体：古典书籍，柔和有书卷气", font: "BodoniSvtyTwoITCTT-BookIta"),
    Option(letter: "C", label: "Baskerville 斜体：老派文学，稳重", font: "Baskerville-SemiBoldItalic"),
    Option(letter: "D", label: "Snell 手写：流畅的花体签名", font: "SnellRoundhand-Bold"),
    Option(letter: "E", label: "Zapfino 书法：最华丽，笔画很长", font: "Zapfino"),
    Option(letter: "F", label: "Savoye 手写：纤细浪漫", font: "SavoyeLetPlain"),
]

let scale: CGFloat = 3
let widthPt: CGFloat = 440
let heightPt: CGFloat = 200
let space = CGColorSpaceCreateDeviceRGB()

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func line(_ text: String, font: CTFont, color: CGColor) -> CTLine {
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ]
    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
}

/// 在「从上往下」的坐标里画一行字：y 是基线到顶部的距离（pt）
func draw(_ ctLine: CTLine, in context: CGContext, x: CGFloat, baselineFromTop: CGFloat) {
    context.textPosition = CGPoint(x: x, y: heightPt - baselineFromTop)
    CTLineDraw(ctLine, context)
}

func width(of ctLine: CTLine) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
}

func render(_ option: Option) throws -> CGImage {
    guard let context = CGContext(
        data: nil,
        width: Int(widthPt * scale),
        height: Int(heightPt * scale),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { throw NSError(domain: "preview", code: 1) }
    context.scaleBy(x: scale, y: scale)

    // 背景：和 App 里的夜空一样（顶上紫蓝，右上角暖橙色的光，几颗星星）
    context.setFillColor(rgb(0x0B0B0E))
    context.fill(CGRect(x: 0, y: 0, width: widthPt, height: heightPt))
    let top = CGGradient(colorsSpace: space, colors: [rgb(0x15131F), rgb(0x0B0B0E)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(top, start: CGPoint(x: 0, y: heightPt), end: CGPoint(x: 0, y: 0), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [rgb(0xFF7A12, 0.16), rgb(0xFF7A12, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: widthPt * 0.92, y: heightPt + 10), startRadius: 0,
        endCenter: CGPoint(x: widthPt * 0.92, y: heightPt + 10), endRadius: 360,
        options: []
    )
    var seed: UInt64 = 0x4E59_5821
    func next() -> CGFloat {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return CGFloat(seed >> 33) / CGFloat(UInt64(1) << 31)
    }
    for _ in 0..<26 {
        let x = next() * widthPt
        let y = next() * heightPt
        let r = 0.5 + next() * 0.9
        context.setFillColor(rgb(0xFFFFFF, 0.15 + next() * 0.35))
        context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    // 方案名
    let small = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 12, nil)
    draw(line("方案 \(option.letter) · \(option.label)", font: small, color: rgb(0xFFA21A)), in: context, x: 16, baselineFromTop: 26)

    // 标题 Nyx：按大写字母高度统一大小（不同字体同样字号看起来大小差很多）
    let probe = CTFontCreateWithName(option.font as CFString, 100, nil)
    let actual = CTFontCopyPostScriptName(probe) as String
    if actual != option.font {
        print("⚠️ 没找到字体 \(option.font)，用的是 \(actual)")
    }
    let capHeight = max(CTFontGetCapHeight(probe), 1)
    let size = min(100 * 30 / capHeight, 64)
    let titleFont = CTFontCreateWithName(option.font as CFString, size, nil)
    let titleBaseline: CGFloat = 92
    draw(line("Nyx", font: titleFont, color: rgb(0xF3F3F5)), in: context, x: 16, baselineFromTop: titleBaseline)

    // 右边圆形「…」按钮
    let buttonCenter = CGPoint(x: widthPt - 16 - 19, y: heightPt - (titleBaseline - 15))
    context.setFillColor(rgb(0x17171C, 0.85))
    context.fillEllipse(in: CGRect(x: buttonCenter.x - 19, y: buttonCenter.y - 19, width: 38, height: 38))
    context.setStrokeColor(rgb(0xFFFFFF, 0.08))
    context.setLineWidth(1)
    context.strokeEllipse(in: CGRect(x: buttonCenter.x - 18.5, y: buttonCenter.y - 18.5, width: 37, height: 37))
    context.setFillColor(rgb(0xF3F3F5))
    for dx in [-6.0, 0.0, 6.0] {
        context.fillEllipse(in: CGRect(x: buttonCenter.x + CGFloat(dx) - 1.7, y: buttonCenter.y - 1.7, width: 3.4, height: 3.4))
    }

    // 排序按钮和「10 个视频」
    let chipFont = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 13.5, nil)
    let chipText = line("最新添加", font: chipFont, color: rgb(0xF3F3F5))
    let arrow = line("↑↓", font: CTFontCreateWithName("PingFangSC-Semibold" as CFString, 12, nil), color: rgb(0xFF7A12))
    let chipWidth = 12 + width(of: arrow) + 6 + width(of: chipText) + 6 + 10 + 12
    let chipTop: CGFloat = 120
    let chipRect = CGRect(x: 16, y: heightPt - chipTop - 32, width: chipWidth, height: 32)
    let capsule = CGPath(roundedRect: chipRect, cornerWidth: 16, cornerHeight: 16, transform: nil)
    context.addPath(capsule)
    context.setFillColor(rgb(0x17171C, 0.85))
    context.fillPath()
    context.addPath(capsule)
    context.setStrokeColor(rgb(0xFFFFFF, 0.08))
    context.strokePath()
    draw(arrow, in: context, x: 28, baselineFromTop: chipTop + 21)
    draw(chipText, in: context, x: 28 + width(of: arrow) + 6, baselineFromTop: chipTop + 21)
    let chevronX = 28 + width(of: arrow) + 6 + width(of: chipText) + 6
    context.setStrokeColor(rgb(0x9C9CA6))
    context.setLineWidth(1.6)
    context.setLineCap(.round)
    let cy = heightPt - chipTop - 16
    context.move(to: CGPoint(x: chevronX, y: cy + 2))
    context.addLine(to: CGPoint(x: chevronX + 4, y: cy - 2))
    context.addLine(to: CGPoint(x: chevronX + 8, y: cy + 2))
    context.strokePath()

    let count = line("10 个视频", font: CTFontCreateWithName("PingFangSC-Medium" as CFString, 12.5, nil), color: rgb(0x9C9CA6))
    draw(count, in: context, x: widthPt - 16 - width(of: count), baselineFromTop: chipTop + 21)
    let sources = line("相册 8  ·  Nyx 文件夹 2", font: CTFontCreateWithName("PingFangSC-Regular" as CFString, 12, nil), color: rgb(0x9C9CA6, 0.85))
    draw(sources, in: context, x: 16, baselineFromTop: chipTop + 32 + 24)

    guard let image = context.makeImage() else { throw NSError(domain: "preview", code: 2) }
    return image
}

func save(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "preview", code: 3)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "preview", code: 4) }
}

let folder = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "font-previews")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var images: [CGImage] = []
for option in options {
    let image = try render(option)
    images.append(image)
    try save(image, to: folder.appendingPathComponent("方案\(option.letter).png"))
    print("已画方案 \(option.letter)：\(option.font)")
}

// 总览：所有方案从上到下拼在一起，中间一条细缝
let gap = 6
let total = CGContext(
    data: nil,
    width: images[0].width,
    height: images.reduce(0) { $0 + $1.height } + gap * (images.count - 1),
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
total.setFillColor(rgb(0x000000))
total.fill(CGRect(x: 0, y: 0, width: total.width, height: total.height))
var y = total.height
for image in images {
    y -= image.height
    total.draw(image, in: CGRect(x: 0, y: y, width: image.width, height: image.height))
    y -= gap
}
try save(total.makeImage()!, to: folder.appendingPathComponent("全部方案.png"))
print("已拼好总览图")
