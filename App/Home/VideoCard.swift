import SwiftUI
import UIKit

/// 首页的一张视频卡片：16:9 缩略图 + 时长角标，下面是标题和「1080p · 1.2 GB」。
struct VideoCard: View {
    let item: VideoItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThumbnailView(item: item)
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
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .task(id: item.id) {
                image = await ThumbnailLoader.shared.thumbnail(for: item)
            }
    }
}
