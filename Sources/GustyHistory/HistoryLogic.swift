import CoreGraphics
import Foundation
import GustyCore

// Pure, deterministic logic for the history browser: filtering, day sections, search, grid
// keyboard navigation, selection and text. No AppKit/SwiftUI state lives here.

enum HistoryFilter: Int, CaseIterable, Identifiable {
    case all
    case screenshots
    case recordings

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .screenshots: "Screenshots"
        case .recordings: "Recordings"
        }
    }

    func includes(_ item: HistoryItem) -> Bool {
        switch self {
        case .all: true
        case .screenshots: !item.isVideo
        case .recordings: item.isVideo
        }
    }
}

/// One day of captures.
struct HistorySection: Identifiable, Equatable {
    /// Start of the day.
    let id: Date
    let title: String
    let items: [HistoryItem]
}

enum HistoryGrouping {
    /// "Today", "Yesterday", a weekday within the last week, then dates.
    static func dayTitle(for date: Date, now: Date, calendar: Calendar, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        if days > 0, days < 7 {
            formatter.setLocalizedDateFormatFromTemplate("EEEE")
        } else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            formatter.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("yMMMMd")
        }
        return formatter.string(from: date)
    }

    /// Groups items (any order) into day sections, newest day first, newest item first.
    static func sections(for items: [HistoryItem], now: Date, calendar: Calendar, locale: Locale = .current) -> [HistorySection] {
        let sorted = items.sorted { $0.date > $1.date }
        var result: [HistorySection] = []
        var currentDay: Date?
        var bucket: [HistoryItem] = []
        func flush() {
            guard let day = currentDay, !bucket.isEmpty else { return }
            result.append(HistorySection(id: day, title: dayTitle(for: day, now: now, calendar: calendar, locale: locale), items: bucket))
        }
        for item in sorted {
            let day = calendar.startOfDay(for: item.date)
            if day != currentDay {
                flush()
                currentDay = day
                bucket = []
            }
            bucket.append(item)
        }
        flush()
        return result
    }
}

/// Matches items against the search field: every word must appear in the item's kind name or
/// in one of its date/time descriptions.
struct HistorySearch {
    let now: Date
    let calendar: Calendar
    let locale: Locale
    private let formatters: [DateFormatter]

    init(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
        var formatters: [DateFormatter] = []
        for style in [DateFormatter.Style.long, .medium, .short] {
            let f = DateFormatter()
            f.calendar = calendar
            f.locale = locale
            f.timeZone = calendar.timeZone
            f.dateStyle = style
            f.timeStyle = .none
            formatters.append(f)
        }
        for template in ["jmm", "EEEE", "MMMM", "MMM"] {
            let f = DateFormatter()
            f.calendar = calendar
            f.locale = locale
            f.timeZone = calendar.timeZone
            f.setLocalizedDateFormatFromTemplate(template)
            formatters.append(f)
        }
        self.formatters = formatters
    }

    static func tokens(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    func searchableText(for item: HistoryItem) -> String {
        var parts = [item.kind.displayName, item.isVideo ? "Recording Video" : "Screenshot Image"]
        parts.append(HistoryGrouping.dayTitle(for: item.date, now: now, calendar: calendar, locale: locale))
        parts += formatters.map { $0.string(from: item.date) }
        parts.append("\(item.pixelWidth)×\(item.pixelHeight) \(item.pixelWidth)x\(item.pixelHeight)")
        return parts.joined(separator: " ")
    }

    func matches(_ item: HistoryItem, query: String) -> Bool {
        let tokens = Self.tokens(query)
        guard !tokens.isEmpty else { return true }
        let text = searchableText(for: item)
        return tokens.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

/// Arrow-key movement in a grid split into sections (each section starts a new row).
enum GridNavigation {
    enum Direction: Equatable { case left, right, up, down }

    /// `index` is the flattened index across sections; returns the new flattened index.
    static func move(from index: Int, direction: Direction, sectionCounts: [Int], columns: Int) -> Int {
        let total = sectionCounts.reduce(0, +)
        guard total > 0 else { return 0 }
        let cols = max(columns, 1)
        let current = min(max(index, 0), total - 1)

        var starts: [Int] = []
        var running = 0
        for count in sectionCounts {
            starts.append(running)
            running += count
        }
        guard let section = sectionCounts.indices.last(where: { starts[$0] <= current && sectionCounts[$0] > 0 }) else { return current }
        let start = starts[section]
        let count = sectionCounts[section]
        let local = current - start
        let row = local / cols
        let col = local % cols

        switch direction {
        case .left:
            return max(current - 1, 0)
        case .right:
            return min(current + 1, total - 1)
        case .down:
            if row < (count - 1) / cols { return start + min(local + cols, count - 1) }
            guard let next = sectionCounts.indices.first(where: { $0 > section && sectionCounts[$0] > 0 }) else { return current }
            return starts[next] + min(col, sectionCounts[next] - 1)
        case .up:
            if row > 0 { return current - cols }
            guard let previous = sectionCounts.indices.last(where: { $0 < section && sectionCounts[$0] > 0 }) else { return current }
            let previousCount = sectionCounts[previous]
            let lastRow = (previousCount - 1) / cols
            return starts[previous] + min(lastRow * cols + col, previousCount - 1)
        }
    }

    /// Columns that fit in `width` for tiles at least `minTileWidth` wide.
    static func columnCount(width: CGFloat, minTileWidth: CGFloat, spacing: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return 1 }
        return max(1, Int((width + spacing) / (minTileWidth + spacing)))
    }
}

/// Finder-style selection: click, ⌘-click toggles, ⇧-click / ⇧-arrow extends from the anchor.
struct GridSelection: Equatable {
    var selected: Set<UUID> = []
    /// Where ⇧-extension starts.
    var anchor: UUID?
    /// The item keyboard navigation moves from.
    var cursor: UUID?

    mutating func click(_ id: UUID, command: Bool, shift: Bool, ordered: [UUID]) {
        if command {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            anchor = id
            cursor = id
        } else if shift, let anchor, ordered.contains(anchor) {
            selected = Self.range(from: anchor, to: id, in: ordered)
            cursor = id
        } else {
            selected = [id]
            anchor = id
            cursor = id
        }
    }

    /// Moves the cursor to `id` (keyboard), extending from the anchor when `extend`.
    mutating func moveCursor(to id: UUID, extend: Bool, ordered: [UUID]) {
        if extend, let anchor, ordered.contains(anchor) {
            selected = Self.range(from: anchor, to: id, in: ordered)
        } else {
            selected = [id]
            anchor = id
        }
        cursor = id
    }

    mutating func selectAll(_ ordered: [UUID]) {
        selected = Set(ordered)
        anchor = ordered.first
        cursor = ordered.last
    }

    mutating func clear() {
        selected = []
        anchor = nil
        cursor = nil
    }

    /// Drops ids that are no longer shown.
    mutating func prune(keeping visible: Set<UUID>) {
        selected.formIntersection(visible)
        if let anchor, !visible.contains(anchor) { self.anchor = nil }
        if let cursor, !visible.contains(cursor) { self.cursor = nil }
    }

    /// Where keyboard navigation starts: the cursor, else the first selected item in order.
    func navigationOrigin(in ordered: [UUID]) -> Int? {
        if let cursor, let i = ordered.firstIndex(of: cursor) { return i }
        return ordered.firstIndex { selected.contains($0) }
    }

    static func range(from a: UUID, to b: UUID, in ordered: [UUID]) -> Set<UUID> {
        guard let i = ordered.firstIndex(of: a), let j = ordered.firstIndex(of: b) else { return [b] }
        return Set(ordered[min(i, j)...max(i, j)])
    }
}

enum HistoryText {
    /// "0:07", "12:30", "1:02:03".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.zeroFormattingBehavior = .dropAll
        let total = seconds.isFinite ? max(0, seconds.rounded()) : 0
        return formatter.string(from: total) ?? duration(seconds)
    }

    /// "Area Screenshot", "Window Screenshot", "Recording".
    static func kindName(for item: HistoryItem) -> String {
        if item.isVideo || item.kind == .recording { return "Recording" }
        switch item.kind {
        case .edited: return "Edited Screenshot"
        case .pasted: return "Pasted Image"
        case .scrolling: return "Scrolling Capture"
        default: return "\(item.kind.displayName) Screenshot"
        }
    }

    /// Under each tile: relative time for today ("5 min. ago"), the time of day otherwise.
    static func tileCaption(for item: HistoryItem, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(item.date, inSameDayAs: now) {
            if now.timeIntervalSince(item.date) < 60 { return "Just now" }
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.unitsStyle = .short
            return formatter.localizedString(for: item.date, relativeTo: now)
        }
        return timeOfDay(item.date, calendar: calendar, locale: locale)
    }

    static func timeOfDay(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// "Area Screenshot, 1440 by 900 pixels, Today, 3:42 PM".
    static func accessibilityLabel(for item: HistoryItem, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var parts = [kindName(for: item)]
        if item.isVideo, let duration = item.duration { parts.append(spokenDuration(duration)) }
        if item.pixelWidth > 0, item.pixelHeight > 0 { parts.append("\(item.pixelWidth) by \(item.pixelHeight) pixels") }
        parts.append(HistoryGrouping.dayTitle(for: item.date, now: now, calendar: calendar, locale: locale))
        parts.append(timeOfDay(item.date, calendar: calendar, locale: locale))
        return parts.joined(separator: ", ")
    }

    /// "Area Screenshot — Nov 9, 2026 at 3:42 PM": the Quick Look title and the tile's tooltip.
    static func displayTitle(for item: HistoryItem, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return "\(kindName(for: item)) — \(formatter.string(from: item.date))"
    }

    /// Base name (no extension) for exported / dragged files, from the user's template.
    static func exportBaseName(for item: HistoryItem, template: String) -> String {
        FileNamer.baseName(template: template, date: item.date, kind: item.kind)
    }

    /// Empty-state explanation including the retention period (0 = forever).
    static func retentionDescription(days: Int) -> String {
        switch days {
        case ..<1: "Captures are kept until you delete them."
        case 1: "Captures are kept for 1 day."
        default: "Captures are kept for \(days) days."
        }
    }

    /// "1 Capture", "12 Captures".
    static func countSubtitle(_ count: Int) -> String {
        count == 1 ? "1 Capture" : "\(count) Captures"
    }

    /// The context-menu item that removes `count` captures from history.
    static func removeMenuTitle(count: Int) -> String {
        count > 1 ? "Remove \(count) Captures from History…" : "Remove from History…"
    }

    /// Alert title and explanation before removing captures from history. `unsavedCount` is how
    /// many have no saved file in the captures folder, i.e. how many will be gone for good.
    static func removalConfirmation(count: Int, unsavedCount: Int) -> (title: String, message: String) {
        let count = max(count, 1)
        let unsaved = min(max(unsavedCount, 0), count)
        let title = count == 1 ? "Remove This Capture from History?" : "Remove \(count) Captures from History?"
        let message: String
        switch (count, unsaved) {
        case (1, 0):
            message = "It’ll be removed from GustyShot’s history on this Mac. The file you saved isn’t affected."
        case (1, _):
            message = "This capture was never saved to a file, so it will be gone for good. You can’t undo this action."
        case (_, 0):
            message = "They’ll be removed from GustyShot’s history on this Mac. Files you saved aren’t affected."
        case (_, count):
            message = "These captures were never saved to files, so they will be gone for good. You can’t undo this action."
        case (_, 1):
            message = "1 of them was never saved to a file and will be gone for good. Files you saved aren’t affected. You can’t undo this action."
        default:
            message = "\(unsaved) of them were never saved to files and will be gone for good. Files you saved aren’t affected. You can’t undo this action."
        }
        return (title, message)
    }
}
