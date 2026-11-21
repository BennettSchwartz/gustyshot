import AppKit
import GustyCore
import SwiftUI

/// One capture in the grid: thumbnail well, duration badge for videos, kind symbol and time.
struct HistoryTile: View {
    let item: HistoryItem
    let isSelected: Bool
    let now: Date
    let coordinator: HistoryCoordinator

    // `@StateObject` rather than `@State`: the SwiftUI `@State` macro plugin isn't part of the
    // Command Line Tools, so `@State` doesn't compile in this package.
    @StateObject private var thumbnail = TileThumbnail()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static let thumbnailHeight: CGFloat = 128
    private static let wellRadius: CGFloat = 10
    private static let tilePadding: CGFloat = 6
    /// Concentric with the well: well radius + padding.
    private static var tileRadius: CGFloat { wellRadius + tilePadding }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            thumbnailWell
            caption
        }
        .padding(Self.tilePadding)
        .background {
            RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        }
        .contentShape(RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous))
        .task(id: item.thumbnailKey) {
            await thumbnail.load(item, coordinator: coordinator)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(HistoryText.accessibilityLabel(for: item, now: now))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(item.isVideo ? "Opens the recording" : "Opens it for annotating")
    }

    private var thumbnailWell: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Self.wellRadius, style: .continuous)
                .fill(.quaternary.opacity(0.7))
            if let image = thumbnail.image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 1.5, y: 1)
                    .padding(8)
            } else {
                Image(systemName: item.isVideo ? "film" : "photo")
                    .font(.title)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.thumbnailHeight)
        .overlay(alignment: .bottomTrailing) {
            if item.isVideo, let duration = item.duration {
                durationBadge(duration)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: Self.wellRadius, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 3)
        }
    }

    private func durationBadge(_ duration: TimeInterval) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "play.fill")
                .imageScale(.small)
            Text(HistoryText.duration(duration))
                .monospacedDigit()
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.black.opacity(reduceTransparency ? 1 : 0.6)))
        .padding(8)
    }

    private var caption: some View {
        HStack(spacing: 4) {
            Image(systemName: item.kind.symbolName)
                .symbolRenderingMode(.hierarchical)
            Text(HistoryText.tileCaption(for: item, now: now))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 2)
        .help(HistoryText.displayTitle(for: item))
    }
}

/// Holds a tile's thumbnail once it has loaded.
@MainActor
final class TileThumbnail: ObservableObject {
    @Published private(set) var image: NSImage?
    private var loadedKey: String?

    func load(_ item: HistoryItem, coordinator: HistoryCoordinator) async {
        guard loadedKey != item.thumbnailKey else { return }
        if let cached = coordinator.thumbnails.cached(item) {
            image = cached
            loadedKey = item.thumbnailKey
            return
        }
        image = nil
        if let loaded = await coordinator.thumbnails.load(item, from: coordinator.store), !Task.isCancelled {
            image = loaded
            loadedKey = item.thumbnailKey
        }
    }
}
