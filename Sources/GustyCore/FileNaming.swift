import Foundation

/// Builds file names from a user template.
///
/// Supported tokens: `{date}` (2026-11-20), `{time}` (21.13.32), `{kind}` (Area, Window, …),
/// `{app}` (window owner, may be empty), `{timestamp}` (Unix seconds).
public enum FileNamer {
    public static let defaultTemplate = "GustyShot {date} at {time}"
    public static let tokens = ["{date}", "{time}", "{kind}", "{app}", "{timestamp}"]

    public static func baseName(template: String, date: Date, kind: CaptureKind, appName: String? = nil) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.dateFormat = "HH.mm.ss"

        var name = template.isEmpty ? defaultTemplate : template
        name = name.replacingOccurrences(of: "{date}", with: dateFormatter.string(from: date))
        name = name.replacingOccurrences(of: "{time}", with: timeFormatter.string(from: date))
        name = name.replacingOccurrences(of: "{kind}", with: kind.displayName)
        name = name.replacingOccurrences(of: "{app}", with: appName ?? "")
        name = name.replacingOccurrences(of: "{timestamp}", with: String(Int(date.timeIntervalSince1970)))
        return sanitize(name)
    }

    /// Removes characters that are illegal or confusing in file names and tidies whitespace.
    public static func sanitize(_ raw: String) -> String {
        var s = raw
        for bad in ["/", ":", "\\", "\0"] {
            s = s.replacingOccurrences(of: bad, with: "-")
        }
        s = s.components(separatedBy: .newlines).joined(separator: " ")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.isEmpty { s = "GustyShot" }
        if s.count > 200 { s = String(s.prefix(200)) }
        return s
    }

    /// `folder/base.ext`, or `folder/base 2.ext`, `base 3.ext`… if that already exists.
    public static func uniqueURL(in folder: URL, baseName: String, fileExtension: String, fileManager: FileManager = .default) -> URL {
        var candidate = folder.appendingPathComponent(baseName).appendingPathExtension(fileExtension)
        var n = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(baseName) \(n)").appendingPathExtension(fileExtension)
            n += 1
        }
        return candidate
    }
}
