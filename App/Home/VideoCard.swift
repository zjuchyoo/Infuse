import SwiftUI
import UIKit

/// 首页的一张视频卡片：16:9 缩略图（底部压暗，右下角时长，看过一部分的有进度条），下面是标题和「1080p · 1.2 GB」。
/// 没看过的视频左上角有个「未看」小标签，看过的在大小后面写着「看过 N 次」（1.6）。
/// 1.2：多选的时候右上角是勾选圈（`selected` 不是 nil）。
/// 1.3.1：换了更讲究的样式（圆角、细亮边、阴影、毛玻璃时长、分辨率小标签），功能不变。
struct VideoCard: View {
    let item: VideoItem
    var progress: Double?
    var watchCount = 0
    var selected: Bool?

    static let cornerRadius: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThumbnailView(item: item, progress: progress, unwatched: watchCount == 0)
                .overlay {
                    if selected == true {
                        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                            .strokeBorder(Palette.orange, lineWidth: 3)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.9), selected ? Palette.orange : Color.black.opacity(0.35))
                            .shadow(color: .black.opacity(0.4), radius: 2)
                            .padding(8)
                            .accessibilityLabel(selected ? "已选中" : "没选中")
                    }
                }
            Text(item.title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .padding(.top, 10)
            MetaLine(item: item, watchCount: watchCount)
                .padding(.top, 4)
        }
        .contentShape(Rectangle())
    }
}

/// 标题下面那一行：来源小图标（相册 / 文件夹）、分辨率小标签、文件大小，右边是看过几次。
private struct MetaLine: View {
    let item: VideoItem
    let watchCount: Int

    var body: some View {
        let resolution = ResolutionLabel.label(width: item.pixelWidth, height: item.pixelHeight)
        let size = SizeFormat.string(bytes: item.fileSize)
        HStack(spacing: 6) {
            Image(systemName: item.isPhoto ? "photo.on.rectangle" : "folder")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.muted.opacity(0.8))
            if let resolution {
                Text(resolution)
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(resolution == "4K" || resolution == "2K" ? Palette.orangeLight : Palette.text.opacity(0.85))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    )
            }
            Text(size ?? " ")
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Palette.muted)
                .minimumScaleFactor(0.8)
            if watchCount > 0 {
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 2.5) {
                    Text("看过")
                    Text("\(watchCount)")
                        .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(Palette.orangeLight)
                    Text("次")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.muted)
                // 卡片窄的时候先挤大小，次数一直写全
                .fixedSize()
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(watchCount > 0 ? "\(item.metaLine)，看过 \(watchCount) 次" : item.metaLine)
    }
}

struct ThumbnailView: View {
    let item: VideoItem
    let progress: Double?
    let unwatched: Bool
    @State private var image: UIImage?
    /// 1.3.2：用户在「重选缩略图」里选了或恢复了，马上换图
    @ObservedObject private var choices = ThumbnailChoices.shared

    init(item: VideoItem, progress: Double? = nil, unwatched: Bool = false) {
        self.item = item
        self.progress = progress
        self.unwatched = unwatched
        // 1.6：往下滚、转屏时新建的卡片，内存里有现成的封面，头一帧就放上，不先闪一下占位图标
        let isChosen = ThumbnailChoices.shared.chosenSeconds(for: item) != nil
        _image = State(initialValue: ThumbnailLoader.shared.remembered(for: item, isChosen: isChosen))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: VideoCard.cornerRadius, style: .continuous)
    }

    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [Palette.surfaceHigh, Palette.surface],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let image {
                    // 竖拍视频铺满 16:9 时上下超出一大截，`clipShape` 只裁画面、不裁点击。iOS 16 上超出的部分（看不见）
                    // 会挡住上面的「排序」和「…」：菜单按钮要系统先找得到它，先找到的却是盖在上面的图片。所以图片不接点击。
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 22))
                        .foregroundStyle(Palette.muted.opacity(0.7))
                }
            }
            // 底部压暗一点，时长和进度条在亮画面上也看得清
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [.black.opacity(0), .black.opacity(0.55)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 46)
                .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                if unwatched {
                    UnwatchedTag()
                        .padding(7)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.duration > 0 {
                    Text(TimeFormat.clock(item.duration))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                        .padding(.trailing, 7)
                        .padding(.bottom, progress == nil ? 7 : 15)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress {
                    ProgressLine(fraction: progress)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 7)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 1))
            // 阴影画在后面一块纯色圆角上（比给整张图加阴影省电，滑动更顺）
            .background(
                shape
                    .fill(Color.black)
                    .shadow(color: .black.opacity(0.5), radius: 9, x: 0, y: 6)
            )
            .task(id: "\(item.id)|\(choices.chosenSeconds(for: item) ?? -1)") {
                // 1.2 智能缩略图：挑好的直接用；还没挑的先放系统小图（相册视频），挑好再换上
                // 1.3.2：用户自己选过的最优先（cached 里先看自己选的）
                let loader = ThumbnailLoader.shared
                if let cached = loader.cached(for: item) {
                    image = cached
                    return
                }
                image = nil
                if let quick = await loader.placeholder(for: item), !Task.isCancelled {
                    image = quick
                }
                if let picked = await loader.smart(for: item), !Task.isCancelled {
                    withAnimation(.easeOut(duration: 0.25)) { image = picked }
                }
            }
    }
}

/// 没看过的视频左上角的「未看」小标签（橙色渐变底、深色字）。
private struct UnwatchedTag: View {
    var body: some View {
        Text("未看")
            .font(.system(size: 9.5, weight: .heavy))
            .foregroundStyle(Palette.chipText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.warmGradient, in: Capsule())
            .accessibilityLabel("没看过")
    }
}

/// 缩略图底部的观看进度条（圆头，橙色渐变）。
private struct ProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                Capsule()
                    .fill(Palette.warmGradient)
                    .frame(width: max(proxy.size.width * CGFloat(min(max(fraction, 0), 1)), 3.5))
            }
        }
        .frame(height: 3.5)
        .accessibilityHidden(true)
    }
}

/// 卡片按下去时轻轻缩一下（松手弹回）。
struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: configuration.isPressed)
    }
}
