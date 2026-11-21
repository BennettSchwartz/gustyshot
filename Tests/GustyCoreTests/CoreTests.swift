import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
@testable import GustyCore

@Suite struct FileNamerTests {
    let date: Date = {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = 20; c.hour = 21; c.minute = 13; c.second = 32
        c.timeZone = TimeZone.current
        return Calendar(identifier: .gregorian).date(from: c)!
    }()

    @Test func defaultTemplate() {
        let name = FileNamer.baseName(template: FileNamer.defaultTemplate, date: date, kind: .area)
        #expect(name == "GustyShot 2026-11-20 at 21.13.32")
    }

    @Test func tokensAndSanitizing() {
        let name = FileNamer.baseName(template: "{kind}/{app}: {date}", date: date, kind: .window, appName: "Safari")
        #expect(name == "Window-Safari- 2026-11-20")
    }

    @Test func emptyAndDotNamesFallBack() {
        #expect(FileNamer.sanitize("   ") == "GustyShot")
        #expect(FileNamer.sanitize("..hidden") == "hidden")
        #expect(FileNamer.baseName(template: "{app}", date: date, kind: .area, appName: nil) == "GustyShot")
    }

    @Test func uniqueURLAppendsCounter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = FileNamer.uniqueURL(in: dir, baseName: "Shot", fileExtension: "png")
        #expect(first.lastPathComponent == "Shot.png")
        try Data().write(to: first)
        let second = FileNamer.uniqueURL(in: dir, baseName: "Shot", fileExtension: "png")
        #expect(second.lastPathComponent == "Shot 2.png")
    }
}

@Suite struct KeyComboTests {
    @Test func displayOrderFollowsHIG() {
        let combo = KeyCombo(keyCode: 0x15, modifiers: UInt32(256 | 512 | 2048 | 4096)) // ⌘⇧⌥⌃ + 4
        #expect(combo.displayString == "⌃⌥⇧⌘4")
        #expect(combo.spokenDescription == "Control Option Shift Command 4")
    }

    @Test func modifierRoundTrip() {
        let combo = KeyCombo(keyCode: 0x00, modifierFlags: [.command, .option])
        #expect(combo.modifierFlags == [.command, .option])
        #expect(combo.isValidGlobalHotkey)
        #expect(!KeyCombo(keyCode: 0x00, modifierFlags: [.shift]).isValidGlobalHotkey)
        #expect(KeyCombo(keyCode: 0x7A, modifierFlags: []).isValidGlobalHotkey) // F1
    }

    @Test func defaultsAreUniqueAndAvoidSystemShortcuts() {
        let combos = HotkeyAction.allCases.compactMap(\.defaultCombo)
        #expect(Set(combos).count == combos.count)
        let systemShortcuts: Set<String> = ["⇧⌘3", "⇧⌘4", "⇧⌘5", "⌃⇧⌘3", "⌃⇧⌘4"]
        #expect(combos.allSatisfy { !systemShortcuts.contains($0.displayString) })
    }

    @Test func defaultsNeverTypeCharacters() {
        for action in HotkeyAction.allCases {
            guard let combo = action.defaultCombo else { continue }
            #expect(combo.isValidGlobalHotkey, "\(action.rawValue)")
            #expect(!combo.typesCharacters, "\(action.rawValue) default \(combo.displayString) types a character")
            #expect(combo.modifiers & UInt32(cmdKey | controlKey) != 0, "\(action.rawValue) needs ⌘ or ⌃")
        }
        #expect(HotkeyAction.captureArea.defaultCombo?.displayString == "⌥⇧⌘4")
    }

    @Test func optionCombosThatTypeCharacters() {
        let opt = UInt32(optionKey), shift = UInt32(shiftKey), cmd = UInt32(cmdKey), ctrl = UInt32(controlKey)
        // ⌥⇧2 types € and ⌥⇧8 types ° (US); ⌥⇧7 is \ (German); ⌥E is a dead key; ⌥Space is a no-break space.
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: opt | shift).typesCharacters)
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_7), modifiers: opt | shift).typesCharacters)
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_E), modifiers: opt).typesCharacters)
        #expect(KeyCombo(keyCode: UInt32(kVK_Space), modifiers: opt).typesCharacters)
        #expect(KeyCombo(keyCode: UInt32(kVK_ANSI_Keypad5), modifiers: opt).typesCharacters)
        // ⌘ or ⌃ makes it a shortcut; function and navigation keys never type text.
        #expect(!KeyCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: opt | shift | cmd).typesCharacters)
        #expect(!KeyCombo(keyCode: UInt32(kVK_ANSI_2), modifiers: opt | ctrl).typesCharacters)
        #expect(!KeyCombo(keyCode: UInt32(kVK_F5), modifiers: opt).typesCharacters)
        #expect(!KeyCombo(keyCode: UInt32(kVK_Return), modifiers: opt).typesCharacters)
        // No ⌥: plain typing, which `isValidGlobalHotkey` already rejects.
        #expect(!KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: shift).typesCharacters)
    }

    @Test func actionTitlesStartWithAVerb() {
        let verbs: Set<Substring> = ["Capture", "Record", "Pin", "Show"]
        for action in HotkeyAction.allCases {
            let first = action.title.split(separator: " ").first ?? ""
            #expect(verbs.contains(first), "“\(action.title)” should start with a verb")
        }
    }

    @Test func codableRoundTrip() throws {
        let map: [String: KeyCombo?] = ["a": KeyCombo(keyCode: 1, modifiers: 256), "b": nil]
        let data = try JSONEncoder().encode(map)
        let back = try JSONDecoder().decode([String: KeyCombo?].self, from: data)
        #expect(back["a"] == .some(KeyCombo(keyCode: 1, modifiers: 256)))
        #expect(back["b"] == .some(nil))
        #expect(back["c"] == nil)
    }
}

@Suite struct ImageTests {
    func solid(_ w: Int, _ h: Int, alpha: Bool = true) -> CGImage {
        let ctx = ImageOps.makeContext(width: w, height: h)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha ? 0.5 : 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    @Test(arguments: ImageFormat.allCases)
    func encodeDecodeRoundTrip(format: ImageFormat) throws {
        let image = solid(40, 20)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: url) }
        try ImageEncoder.write(image, to: url, format: format, scale: 2)
        let loaded = try #require(ImageEncoder.load(url))
        #expect(loaded.image.width == 40)
        #expect(loaded.image.height == 20)
        #expect(loaded.scale == 2)
    }

    @Test func cropUsesTopLeftPixelOrigin() throws {
        // Top half red, bottom half blue (in CG bottom-up drawing, blue is drawn at y 0..<5).
        let ctx = ImageOps.makeContext(width: 10, height: 10)!
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 5))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 5, width: 10, height: 5))
        let image = ctx.makeImage()!
        let top = try #require(ImageOps.crop(image, toPixelRect: CGRect(x: 0, y: 0, width: 10, height: 5)))
        let px = try #require(ImageOps.rgbaBytes(top))
        #expect(px.bytes[0] == 255 && px.bytes[2] == 0, "top crop should be red")
    }

    @Test func cropOutsideBoundsIsNil() {
        #expect(ImageOps.crop(solid(10, 10), toPixelRect: CGRect(x: 20, y: 20, width: 5, height: 5)) == nil)
    }

    @Test func thumbnailNeverUpscales() throws {
        let image = solid(100, 50)
        #expect(ImageOps.thumbnail(image, maxPixel: 200)?.width == 100)
        let t = try #require(ImageOps.thumbnail(image, maxPixel: 50))
        #expect(t.width == 50 && t.height == 25)
    }

    @Test func rgbaRoundTrip() throws {
        let bytes: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]
        let image = try #require(ImageOps.image(fromRGBA: bytes, width: 2, height: 2))
        let back = try #require(ImageOps.rgbaBytes(image))
        #expect(back.bytes == bytes)
    }

    @Test func jpegFlattensAlpha() throws {
        let data = try ImageEncoder.encode(solid(8, 8), format: .jpeg)
        #expect(!data.isEmpty)
    }
}

@Suite struct GeometryTests {
    @Test func appKitQuartzFlipIsAnInvolution() {
        let r = CGRect(x: 10, y: 20, width: 300, height: 200)
        #expect(ScreenGeometry.appKitRect(fromQuartz: ScreenGeometry.quartzRect(fromAppKit: r)) == r)
    }

    @Test func captureSizes() {
        let ctx = ImageOps.makeContext(width: 200, height: 100)!
        let c = Capture(image: ctx.makeImage()!, scale: 2, kind: .area)
        #expect(c.pointSize == CGSize(width: 100, height: 50))
        #expect(c.pixelSize == CGSize(width: 200, height: 100))
        let edited = c.replacingImage(ctx.makeImage()!, kind: .edited)
        #expect(edited.id != c.id && edited.kind == .edited && edited.scale == 2)
    }

    @Test func replacingImageKeepsSourceRectOnlyForTheSameSize() throws {
        let ctx = try #require(ImageOps.makeContext(width: 200, height: 100))
        let rect = CGRect(x: 10, y: 20, width: 100, height: 50)
        let c = Capture(image: try #require(ctx.makeImage()), scale: 2, kind: .area, sourceRect: rect)
        let annotated = c.replacingImage(try #require(ctx.makeImage()), kind: .edited)
        #expect(annotated.sourceRect == rect)
        let cropped = c.replacingImage(try #require(ImageOps.makeContext(width: 120, height: 100)?.makeImage()), kind: .edited)
        #expect(cropped.sourceRect == nil)
        #expect(cropped.scale == 2)
    }
}

@Suite struct ExporterTests {
    func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GustyCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func writeNewFileNeverOverwrites() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try CaptureExporter.writeNewFile(Data("one".utf8), in: dir, baseName: "Shot", fileExtension: "png")
        let second = try CaptureExporter.writeNewFile(Data("two".utf8), in: dir, baseName: "Shot", fileExtension: "png")
        #expect(first.lastPathComponent == "Shot.png")
        #expect(second.lastPathComponent == "Shot 2.png")
        #expect(try Data(contentsOf: first) == Data("one".utf8))
        #expect(try Data(contentsOf: second) == Data("two".utf8))
    }

    @Test func concurrentWritesWithTheSameNameAllSurvive() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let count = 24
        let urls = try await withThrowingTaskGroup(of: (Int, URL).self) { group in
            for i in 0..<count {
                group.addTask {
                    (i, try CaptureExporter.writeNewFile(Data("capture \(i)".utf8), in: dir, baseName: "GustyShot 2026-11-20 at 21.13.32", fileExtension: "png"))
                }
            }
            var result: [Int: URL] = [:]
            for try await (i, url) in group { result[i] = url }
            return result
        }
        #expect(Set(urls.values).count == count, "two writes picked the same name")
        for (i, url) in urls {
            #expect(try Data(contentsOf: url) == Data("capture \(i)".utf8), "\(url.lastPathComponent) was overwritten")
        }
    }

    @Test func writeNewFileSkipsADanglingSymlink() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = dir.appendingPathComponent("Shot.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir.appendingPathComponent("missing"))
        let url = try CaptureExporter.writeNewFile(Data("x".utf8), in: dir, baseName: "Shot", fileExtension: "png")
        #expect(url.lastPathComponent == "Shot 2.png")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("missing").path))
    }

    @Test func saveWritesUniqueFilesForCapturesInTheSameSecond() async throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = try #require(ImageOps.makeContext(width: 64, height: 64))
        let image = try #require(ctx.makeImage())
        let date = Date()
        let a = Capture(image: image, scale: 2, kind: .fullscreen, date: date)
        let b = Capture(image: image, scale: 2, kind: .fullscreen, date: date)
        async let first = Task.detached { try CaptureExporter.save(a, in: dir) }.value
        async let second = Task.detached { try CaptureExporter.save(b, in: dir) }.value
        let urls = try await [first, second]
        #expect(urls[0] != urls[1])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2)
    }

    @Test func clipboardImageHasPNGAndPointSizedTIFF() throws {
        let ctx = try #require(ImageOps.makeContext(width: 40, height: 20))
        let clip = ClipboardImage(Capture(image: try #require(ctx.makeImage()), scale: 2, kind: .area))
        let png = try #require(clip.png)
        let pngURL = try writeTemp(png, ext: "png")
        defer { try? FileManager.default.removeItem(at: pngURL) }
        #expect(ImageEncoder.load(pngURL)?.scale == 2)
        let tiff = try #require(clip.tiff)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        #expect(rep.pixelsWide == 40 && rep.size.width == 20)
    }

    func writeTemp(_ data: Data, ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).\(ext)")
        try data.write(to: url)
        return url
    }

    @Test func removingTemporaryFilesForACapture() throws {
        let id = UUID()
        let share = CaptureExporter.historyShareDirectory(for: id)
        let drag = CaptureExporter.temporaryDirectory().appendingPathComponent(id.uuidString, isDirectory: true)
        for dir in [share, drag] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: dir.appendingPathComponent("Shot.png"))
        }
        CaptureExporter.removeTemporaryFiles(forCaptureID: id)
        #expect(!FileManager.default.fileExists(atPath: share.path))
        #expect(!FileManager.default.fileExists(atPath: drag.path))
    }
}

@Suite struct SaveLocationTests {
    @Test func folderInTheTrashIsNotUsable() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("GustyCoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let normal = base.appendingPathComponent("Screenshots", isDirectory: true)
        let trashed = base.appendingPathComponent(".Trash/Screenshots", isDirectory: true)
        let volumeTrash = base.appendingPathComponent(".Trashes/501/Screenshots", isDirectory: true)
        for dir in [normal, trashed, volumeTrash] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let file = base.appendingPathComponent("file.png")
        try Data().write(to: file)
        #expect(SaveLocation.isUsableFolder(normal))
        #expect(!SaveLocation.isUsableFolder(trashed))
        #expect(!SaveLocation.isUsableFolder(volumeTrash))
        #expect(!SaveLocation.isUsableFolder(file))
        #expect(!SaveLocation.isUsableFolder(base.appendingPathComponent("gone", isDirectory: true)))
    }
}

@Suite(.serialized) @MainActor struct HistoryStoreTests {
    func makeStore() throws -> (HistoryStore, URL) {
        Prefs.registerDefaults()   // volatile registration domain only
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GustyCoreTests-History-\(UUID().uuidString)", isDirectory: true)
        return (HistoryStore(directory: dir), dir)
    }

    func waitForItems(_ store: HistoryStore) async throws {
        let deadline = Date().addingTimeInterval(10)
        while store.items.isEmpty && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func savedPathSetWhileRecordingIsKept() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard Prefs.historyEnabled else { return }   // history is off in the current user's defaults
        let ctx = try #require(ImageOps.makeContext(width: 300, height: 200))
        let capture = Capture(image: try #require(ctx.makeImage()), scale: 2, kind: .area)
        let saved = dir.appendingPathComponent("Saved.png")
        store.record(capture, savedURL: nil)
        // Quick Access's Save finished before the history write did.
        store.setSavedURL(saved, forItemWithID: capture.id)
        try await waitForItems(store)
        let item = try #require(store.items.first)
        #expect(item.id == capture.id)
        #expect(item.savedPath == saved.path)
    }

    @Test func savedPathForAnUnknownItemIsIgnored() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.setSavedURL(dir.appendingPathComponent("x.png"), forItemWithID: UUID())
        #expect(store.items.isEmpty)
    }

    @Test func reloadedCaptureKeepsTheItemID() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard Prefs.historyEnabled else { return }
        let ctx = try #require(ImageOps.makeContext(width: 30, height: 20))
        let capture = Capture(image: try #require(ctx.makeImage()), scale: 1, kind: .window)
        store.record(capture, savedURL: nil)
        try await waitForItems(store)
        let item = try #require(store.items.first)
        let reloaded = try #require(store.capture(for: item))
        #expect(reloaded.id == item.id)
    }

    @Test func savedURLRequiresAReadableFile() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Saved.png")
        try Data("x".utf8).write(to: file)
        var item = HistoryItem(id: UUID(), date: Date(), kind: .area, fileName: "x.png",
                               pixelWidth: 1, pixelHeight: 1, scale: 1, isVideo: false, savedPath: file.path)
        #expect(store.savedURL(for: item)?.path == file.path)
        item.savedPath = dir.appendingPathComponent("Missing.png").path
        #expect(store.savedURL(for: item) == nil)
        item.savedPath = nil
        #expect(store.savedURL(for: item) == nil)
    }

    @Test func removingAnItemDeletesItsShareCopy() throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = HistoryItem(id: UUID(), date: Date(), kind: .area, fileName: "gone.png",
                               pixelWidth: 1, pixelHeight: 1, scale: 1, isVideo: false)
        let share = CaptureExporter.historyShareDirectory(for: item.id)
        try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: share.appendingPathComponent("Shot.png"))
        store.remove(item)
        #expect(!FileManager.default.fileExists(atPath: share.path))
    }
}

/// A capture waits to be saved while its floating thumbnail shows, so Copy on the thumbnail can
/// keep it out of the save folder.
@Suite struct ThumbnailSaveTests {
    @Test func savesWhenTheThumbnailCloses() {
        #expect(Prefs.savesWhenThumbnailCloses(save: true, showThumbnail: true, openEditor: false))
    }

    @Test func savesAtOnceOtherwise() {
        // No thumbnail to hold the save, or the editor needs the file now.
        #expect(!Prefs.savesWhenThumbnailCloses(save: true, showThumbnail: false, openEditor: false))
        #expect(!Prefs.savesWhenThumbnailCloses(save: true, showThumbnail: true, openEditor: true))
        // Nothing to save.
        #expect(!Prefs.savesWhenThumbnailCloses(save: false, showThumbnail: true, openEditor: false))
    }
}

@Suite struct TemporaryFileSweepTests {
    @Test func keepsFilesInUse() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("GustySweepTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let old = Date().addingTimeInterval(-10 * 3600)
        var files: [URL] = []
        for name in ["Recording-held.mp4", "Recording-done.mp4", "fresh.png"] {
            let url = dir.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            if name != "fresh.png" { try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
            files.append(url)
        }
        CaptureExporter.cleanTemporaryFiles(olderThan: 2 * 3600, keeping: [files[0]], in: dir)
        #expect(fm.fileExists(atPath: files[0].path))    // a thumbnail still needs it
        #expect(!fm.fileExists(atPath: files[1].path))   // old and unused
        #expect(fm.fileExists(atPath: files[2].path))    // too new
    }
}
