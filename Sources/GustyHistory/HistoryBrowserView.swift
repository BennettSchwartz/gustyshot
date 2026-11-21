import AppKit
import GustyCore
import SwiftUI

/// The window's content: the thumbnail grid, or an empty state.
struct HistoryBrowserView: View {
    @ObservedObject var store: HistoryStore
    @ObservedObject var model: HistoryBrowserModel
    let coordinator: HistoryCoordinator

    @AppStorage(Prefs.Key.historyEnabled) private var historyEnabled = true
    @AppStorage(Prefs.Key.historyRetentionDays) private var retentionDays = 30

    var body: some View {
        // Re-render every minute so relative times and "Today"/"Yesterday" stay current.
        TimelineView(.everyMinute) { context in
            content(now: context.date)
        }
        .frame(minWidth: 560, minHeight: 400)
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let sections = model.sections(from: store.items, now: now)
        if store.items.isEmpty {
            emptyHistory
        } else if sections.isEmpty {
            noMatches
        } else {
            HistoryGrid(sections: sections, now: now, model: model, coordinator: coordinator)
        }
    }

    @ViewBuilder
    private var emptyHistory: some View {
        if historyEnabled {
            ContentUnavailableView {
                Label("No Captures Yet", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("Screenshots and recordings you take appear here. Your history is stored only on this Mac and never leaves it. \(HistoryText.retentionDescription(days: retentionDays))")
            }
        } else {
            ContentUnavailableView {
                Label("History Is Off", systemImage: "clock.badge.xmark")
            } description: {
                Text("Turn on capture history in Settings to find your recent screenshots and recordings here. History is stored only on this Mac.")
            } actions: {
                Button("Open Settings…") { AppRouter.shared.openSettings() }
            }
        }
    }

    @ViewBuilder
    private var noMatches: some View {
        let trimmed = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            ContentUnavailableView.search(text: trimmed)
        } else {
            ContentUnavailableView {
                Label(
                    model.filter == .recordings ? "No Recordings" : "No Screenshots",
                    systemImage: model.filter == .recordings ? "video.slash" : "photo"
                )
            } description: {
                Text(model.filter == .recordings
                     ? "Screen recordings you make appear here."
                     : "Screenshots you take appear here.")
            } actions: {
                Button("Show All Captures") { model.filter = .all }
            }
        }
    }
}

/// Day-sectioned grid with mouse and keyboard selection.
private struct HistoryGrid: View {
    let sections: [HistorySection]
    let now: Date
    @ObservedObject var model: HistoryBrowserModel
    let coordinator: HistoryCoordinator

    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let spacing: CGFloat = 14
    private let minTileWidth: CGFloat = 168
    private let padding: CGFloat = 20

    var body: some View {
        GeometryReader { geometry in
            let columns = GridNavigation.columnCount(
                width: geometry.size.width - 2 * padding,
                minTileWidth: minTileWidth,
                spacing: spacing
            )
            let selectedVisible = coordinator.selectedItems()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: columns),
                        alignment: .leading,
                        spacing: spacing,
                        pinnedViews: [.sectionHeaders]
                    ) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.items) { item in
                                    tile(for: item, selectedVisible: selectedVisible)
                                }
                            } header: {
                                SectionHeader(title: section.title)
                            }
                        }
                    }
                    .padding(padding)
                }
                .background {
                    // Clicking empty space clears the selection.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            coordinator.clearSelection()
                            isFocused = true
                        }
                }
                .focusable()
                .focused($isFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                    let direction: GridNavigation.Direction = switch press.key {
                    case .upArrow: .up
                    case .downArrow: .down
                    case .leftArrow: .left
                    default: .right
                    }
                    coordinator.move(direction, extend: press.modifiers.contains(.shift))
                    return .handled
                }
                .onKeyPress(.return, phases: .down) { _ in
                    coordinator.openSelection()
                    return .handled
                }
                .onKeyPress(.space, phases: .down) { _ in
                    coordinator.toggleQuickLook()
                    return .handled
                }
                // Fallbacks for ⌘A / ⌘C when the app has no Edit menu to route them.
                .onKeyPress(keys: ["a", "c"], phases: .down) { press in
                    guard press.modifiers == .command else { return .ignored }
                    if press.key == "a" { coordinator.selectAll() } else { coordinator.copySelection() }
                    return .handled
                }
                .onCommand(#selector(NSText.selectAll(_:))) { coordinator.selectAll() }
                .onCommand(#selector(NSText.copy(_:))) { coordinator.copySelection() }
                .onDeleteCommand { coordinator.deleteSelection() }
                .onExitCommand { coordinator.clearSelection() }
                .onChange(of: columns, initial: true) { _, newValue in
                    model.columns = newValue
                }
                .onChange(of: model.scrollTarget) { _, target in
                    guard let target else { return }
                    if reduceMotion {
                        proxy.scrollTo(target)
                    } else {
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(target) }
                    }
                }
                .onAppear { isFocused = true }
            }
        }
    }

    private func tile(for item: HistoryItem, selectedVisible: [HistoryItem]) -> some View {
        let isSelected = model.selection.selected.contains(item.id)
        let deleteTargets = isSelected && selectedVisible.count > 1 ? selectedVisible : [item]
        return HistoryTile(
            item: item,
            isSelected: isSelected,
            now: now,
            coordinator: coordinator
        )
        .id(item.id)
        .onTapGesture {
            coordinator.click(item)
            isFocused = true
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { coordinator.open(item) })
        .onDrag {
            coordinator.itemProvider(for: item)
        } preview: {
            DragPreview(image: coordinator.thumbnails.cached(item), isVideo: item.isVideo)
        }
        .contextMenu {
            HistoryContextMenu(
                item: item,
                hasSavedFile: coordinator.savedFileExists(item),
                deleteTargets: deleteTargets,
                coordinator: coordinator
            )
        }
        .accessibilityAction { coordinator.open(item) }
        .accessibilityActions {
            Button("Copy") { coordinator.copy(item) }
            if !item.isVideo {
                Button("Pin to Screen") { coordinator.pin(item) }
            }
            Button("Remove from History") { coordinator.delete([item]) }
        }
    }
}

/// A day header ("Today", "Yesterday", "Monday", "November 9").
private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct HistoryContextMenu: View {
    let item: HistoryItem
    let hasSavedFile: Bool
    /// The clicked item, or the whole selection when the clicked item is part of it.
    let deleteTargets: [HistoryItem]
    let coordinator: HistoryCoordinator

    var body: some View {
        if item.isVideo {
            Button("Open", systemImage: "play") { coordinator.open(item) }
        } else {
            Button("Annotate", systemImage: "pencil.tip.crop.circle") { coordinator.open(item) }
        }
        Button("Copy", systemImage: "doc.on.doc") { coordinator.copy(item) }
        if !item.isVideo {
            Button("Pin to Screen", systemImage: "pin") { coordinator.pin(item) }
        }
        if hasSavedFile {
            Button("Show in Finder", systemImage: "folder") { coordinator.showInFinder(item) }
        }
        Button("Save As…", systemImage: "square.and.arrow.down") { coordinator.saveAs(item) }
        Divider()
        Button(HistoryText.removeMenuTitle(count: deleteTargets.count), systemImage: "trash", role: .destructive) {
            coordinator.delete(deleteTargets)
        }
    }
}

private struct DragPreview: View {
    let image: NSImage?
    let isVideo: Bool

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: isVideo ? "film" : "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 160, maxHeight: 120)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
