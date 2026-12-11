import SwiftUI
import UIKit

/// 首页的一张视频卡片：16:9 缩略图 + 时长角标，下面是标题和「1080p · 1.2 GB」。
/// 没看过的视频左上角有个橙色小圆点；看过一部分的，缩略图底部有一条进度条。
/// 1.2：多选的时候右上角是勾选圈（`selected` 不是 nil）。
struct VideoCard: View {
    let item: VideoItem
    var progress: Double?
    var unwatched = false
    var selected: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThumbnailView(item: item, progress: progress, unwatched: unwatched)
                .overlay {
                    if selected == true {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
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
                            .padding(7)
                            .accessibilityLabel(selected ? "已选中" : "没选中")
                    }
                }
            Text(item.title)
                .font(.system(size: 14))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .padding(.top, 8)
            Text(item.metaLine.isEmpty ? " " : item.metaLine)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .padding(.top, 2)
        }
        .contentShape(Rectangle())
    }
}

struct ThumbnailView: View {
    let item: VideoItem
    var progress: Double?
    var unwatched = false
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(Palette.surfaceHigh)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 22))
                        .foregroundStyle(Palette.muted)
                }
            }
            .overlay(alignment: .topLeading) {
                if unwatched {
                    Circle()
                        .fill(Palette.orange)
                        .frame(width: 8, height: 8)
                        .padding(8)
                        .accessibilityLabel("没看过")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.duration > 0 {
                    Text(TimeFormat.clock(item.duration))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .padding(.trailing, 6)
                        .padding(.bottom, 7)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress {
                    ProgressLine(fraction: progress)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .task(id: item.id) {
                // 1.2 智能缩略图：挑好的直接用；还没挑的先放系统小图（相册视频），挑好再换上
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

/// 缩略图底部 3pt 的观看进度条（橙色渐变）。
private struct ProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.white.opacity(0.22))
                Rectangle()
                    .fill(LinearGradient(
                        colors: [Palette.orangeDeep, Palette.orangeLight],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    .frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 3)
    }
}
