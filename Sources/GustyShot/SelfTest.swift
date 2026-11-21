import AppKit
import Carbon.HIToolbox
import CoreImage
import GustyAnnotate
import GustyCore
import GustyScroll
import GustyText
import Security

/// `GustyShot --self-test`: headless checks of the pieces that don't need the screen. Creates no
/// windows, triggers no permission prompts, touches no user data except a probe file in the save
/// folder (deleted again). Prints one line per check and exits 0 when all pass, 1 otherwise.
enum SelfTest {
    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    static func runAndExit() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            let passed = await runAll()
            exit(passed ? 0 : 1)
        }
        // Serve the main actor from the main run loop, as the running app does (without NSApplication).
        while true { RunLoop.main.run() }
    }

    @MainActor
    static func runAll() async -> Bool {
        print("GustyShot \(AppInfo.version) self-test")
        let checks: [(String, @MainActor () async throws -> String)] = [
            ("Preference defaults", checkPrefs),
            ("File naming", checkFileNamer),
            ("Image encoding round-trip", checkImageEncoder),
            ("History store", checkHistoryStore),
            ("Scrolling stitcher", checkScrollStitcher),
            ("Text recognition", checkTextRecognizer),
            ("Annotation renderer", checkAnnotationRenderer),
            ("App Sandbox", checkSandbox),
            ("Save folder writable", checkSaveFolder),
            ("macOS shortcut detection", checkSystemShortcuts),
            ("Setup state", checkSetupState),
        ]
        var failures = 0
        for (name, check) in checks {
            let start = Date()
            do {
                let detail = try await check()
                print("PASS  \(name): \(detail)\(timing(since: start))")
            } catch {
                failures += 1
                print("FAIL  \(name): \(error)\(timing(since: start))")
            }
        }
        let passed = checks.count - failures
        print(failures == 0 ? "All \(checks.count) checks passed." : "\(passed) of \(checks.count) checks passed.")
        return failures == 0
    }

    private static func timing(since start: Date) -> String {
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        return ms >= 250 ? " (\(ms) ms)" : ""
    }

    private static func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw Failure(message()) }
    }

    private static func makeTemporaryDirectory(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GustyShot-SelfTest-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Checks

    private static func checkPrefs() throws -> String {
        let registered = UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
        let expected = [
            Prefs.Key.imageFormat, Prefs.Key.jpegQuality, Prefs.Key.fileNameTemplate,
            Prefs.Key.afterCaptureShowQuickAccess, Prefs.Key.afterCaptureCopyToClipboard,
            Prefs.Key.afterCaptureSave, Prefs.Key.afterCaptureOpenEditor, Prefs.Key.quickAccessAutoClose,
            Prefs.Key.quickAccessAutoCloseDelay, Prefs.Key.quickAccessSide, Prefs.Key.playSounds,
            Prefs.Key.includeWindowShadow, Prefs.Key.hideDesktopIcons, Prefs.Key.showCursorInScreenshots,
            Prefs.Key.showMagnifier, Prefs.Key.downscaleRetina, Prefs.Key.selfTimerSeconds,
            Prefs.Key.recordFPS, Prefs.Key.recordResolution, Prefs.Key.recordShowCursor, Prefs.Key.recordShowClicks,
            Prefs.Key.recordMicrophone, Prefs.Key.recordSystemAudio, Prefs.Key.historyEnabled,
            Prefs.Key.historyRetentionDays, Prefs.Key.hasCompletedOnboarding,
        ]
        let missing = expected.filter { registered[$0] == nil }
        try require(missing.isEmpty, "not registered: \(missing.joined(separator: ", "))")
        try require(registered[Prefs.Key.imageFormat] as? String == ImageFormat.png.rawValue, "default image format isn't PNG")
        try require(registered[Prefs.Key.fileNameTemplate] as? String == FileNamer.defaultTemplate, "default file-name template differs")
        try require((1...60).contains(Prefs.selfTimerSeconds), "self-timer out of range")
        try require(Prefs.recordFPSRange.contains(Prefs.recordFPS), "recording frame rate out of range")
        let actions = HotkeyAction.allCases.compactMap { $0.defaultCombo }
        try require(Set(actions).count == actions.count, "two default shortcuts are the same")
        return "\(expected.count) keys registered, \(actions.count) default shortcuts, all distinct"
    }

    private static func checkFileNamer() throws -> String {
        var parts = DateComponents()
        parts.calendar = Calendar(identifier: .gregorian)
        parts.timeZone = TimeZone.current
        parts.year = 2026; parts.month = 11; parts.day = 20
        parts.hour = 21; parts.minute = 13; parts.second = 32
        guard let date = parts.date else { throw Failure("couldn't build a test date") }

        let name = FileNamer.baseName(template: FileNamer.defaultTemplate, date: date, kind: .area)
        try require(name == "GustyShot 2026-11-20 at 21.13.32", "default template gave “\(name)”")
        let custom = FileNamer.baseName(template: "{kind} {app} {timestamp}", date: date, kind: .window, appName: "Notes")
        try require(custom == "Window Notes \(Int(date.timeIntervalSince1970))", "custom template gave “\(custom)”")
        let empty = FileNamer.baseName(template: "{app}", date: date, kind: .area, appName: nil)
        try require(empty == "GustyShot", "empty result wasn't replaced (“\(empty)”)")
        let clean = FileNamer.sanitize("  ..a/b:c\\d\nline  ")
        try require(clean == "a-b-c-d line", "sanitize gave “\(clean)”")

        let dir = try makeTemporaryDirectory("Names")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = FileNamer.uniqueURL(in: dir, baseName: "Shot", fileExtension: "png")
        try Data().write(to: first)
        let second = FileNamer.uniqueURL(in: dir, baseName: "Shot", fileExtension: "png")
        try require(first.lastPathComponent == "Shot.png" && second.lastPathComponent == "Shot 2.png",
                    "unique names were \(first.lastPathComponent), \(second.lastPathComponent)")
        return "templates, sanitising and unique names"
    }

    /// An opaque test pattern: gradients plus a checker so any resampling would show.
    private static func testPattern(width: Int, height: Int) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                bytes[i] = UInt8((x * 255) / max(width - 1, 1))
                bytes[i + 1] = UInt8((y * 255) / max(height - 1, 1))
                bytes[i + 2] = (x / 4 + y / 4) % 2 == 0 ? 40 : 220
            }
        }
        return ImageOps.image(fromRGBA: bytes, width: width, height: height)
    }

    private static func checkImageEncoder() throws -> String {
        guard let image = testPattern(width: 64, height: 48),
              let original = ImageOps.rgbaBytes(image) else { throw Failure("couldn't draw the test image") }
        let dir = try makeTemporaryDirectory("Encode")
        defer { try? FileManager.default.removeItem(at: dir) }

        var sizes: [String] = []
        for format in ImageFormat.allCases {
            let url = dir.appendingPathComponent("pattern").appendingPathExtension(format.fileExtension)
            try ImageEncoder.write(image, to: url, format: format, quality: 0.9, scale: 2)
            guard let loaded = ImageEncoder.load(url) else { throw Failure("\(format.displayName) file couldn't be read back") }
            try require(loaded.image.width == 64 && loaded.image.height == 48,
                        "\(format.displayName) came back \(loaded.image.width)×\(loaded.image.height)")
            try require(loaded.scale == 2, "\(format.displayName) lost its 2x scale (got \(loaded.scale))")
            if format == .png {
                guard let decoded = ImageOps.rgbaBytes(loaded.image) else { throw Failure("PNG pixels unreadable") }
                try require(decoded.bytes == original.bytes, "PNG pixels changed in the round-trip")
            }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            sizes.append("\(format.displayName) \(bytes) B")
        }
        return "64×48 @2x, PNG lossless; " + sizes.joined(separator: ", ")
    }

    @MainActor
    private static func checkHistoryStore() async throws -> String {
        let dir = try makeTemporaryDirectory("History")
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let image = testPattern(width: 120, height: 80) else { throw Failure("couldn't draw the test image") }

        let store = HistoryStore(directory: dir)
        try require(store.items.isEmpty, "a new store isn't empty")
        guard Prefs.historyEnabled else {
            return "store created; recording skipped because history is turned off in Settings"
        }

        let capture = Capture(image: image, scale: 2, kind: .area)
        store.record(capture, savedURL: nil)
        let deadline = Date().addingTimeInterval(10)
        while store.items.isEmpty && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let item = store.items.first else { throw Failure("the capture never appeared in history") }
        try require(item.id == capture.id && item.kind == .area && !item.isVideo, "recorded item has the wrong metadata")
        try require(item.pixelWidth == 120 && item.pixelHeight == 80 && item.scale == 2, "recorded item has the wrong size")
        try require(FileManager.default.fileExists(atPath: store.url(for: item).path), "image file missing")
        try require(store.thumbnailURL(for: item).map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
                    "thumbnail missing")

        let reopened = HistoryStore(directory: dir)
        try require(reopened.items.map(\.id) == [capture.id], "index didn't persist")
        guard let restored = reopened.capture(for: item) else { throw Failure("capture couldn't be reloaded") }
        try require(restored.image.width == 120 && restored.image.height == 80 && restored.scale == 2,
                    "reloaded capture is \(restored.image.width)×\(restored.image.height) @\(restored.scale)x")

        let fileURL = reopened.url(for: item)
        reopened.remove(item)
        try require(reopened.items.isEmpty && !FileManager.default.fileExists(atPath: fileURL.path), "remove() left files behind")
        return "record, thumbnail, persist, reload and remove in a temporary folder"
    }

    private static func checkScrollStitcher() throws -> String {
        let width = 240
        let pageHeight = 1_300
        let frameHeight = 360
        var bytes = [UInt8](repeating: 255, count: width * pageHeight * 4)
        var state: UInt64 = 0x5EED_5EED
        func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        // Text-like content: short runs of dark "glyphs" on white rows, with some blank lines.
        for y in 0..<pageHeight where (y / 6) % 5 != 4 {
            var x = Int(next() % 8)
            while x < width {
                let run = 1 + Int(next() % 5)
                let shade = UInt8(next() % 120)
                for xx in x..<min(x + run, width) {
                    let i = (y * width + xx) * 4
                    bytes[i] = shade; bytes[i + 1] = shade; bytes[i + 2] = UInt8(next() % 256)
                }
                x += run + 1 + Int(next() % 6)
            }
        }
        guard let page = ImageOps.image(fromRGBA: bytes, width: width, height: pageHeight) else {
            throw Failure("couldn't draw the test page")
        }
        let offsets = [0, 70, 160, 160, 300, 420, 560, 700, 830, pageHeight - frameHeight]
        let frames = offsets.compactMap { ImageOps.crop(page, toPixelRect: CGRect(x: 0, y: $0, width: width, height: frameHeight)) }
        try require(frames.count == offsets.count, "couldn't slice the test frames")

        guard let stitched = ScrollStitcher.stitch(frames) else { throw Failure("stitch returned nil") }
        try require(stitched.width == width && stitched.height == pageHeight,
                    "stitched \(stitched.width)×\(stitched.height), expected \(width)×\(pageHeight)")
        guard let result = ImageOps.rgbaBytes(stitched), let expected = ImageOps.rgbaBytes(page) else {
            throw Failure("couldn't read pixels back")
        }
        try require(result.bytes == expected.bytes, "stitched pixels differ from the original page")
        return "\(frames.count) frames (one duplicate) → \(width)×\(pageHeight), pixel-exact"
    }

    private static func qrCode(_ payload: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let padded = output.transformed(by: CGAffineTransform(translationX: 40, y: 40))
            .composited(over: CIImage(color: .white).cropped(to: output.extent.insetBy(dx: -40, dy: -40).offsetBy(dx: 40, dy: 40)))
        return CIContext().createCGImage(padded, from: padded.extent)
    }

    private static func checkTextRecognizer() async throws -> String {
        guard let image = SampleImages.text(["Private screenshots", "stay on this Mac 2026"], width: 900, height: 240) else {
            throw Failure("couldn't render the test text")
        }
        let result = try await TextRecognizer.recognize(in: image)
        let lines = result.text.split(separator: "\n").map { $0.lowercased() }
        let first = lines.firstIndex { $0.contains("private") && $0.contains("screenshots") }
        let second = lines.firstIndex { $0.contains("this mac") && $0.contains("2026") }
        guard let first, let second else {
            throw Failure("expected two lines, got \(result.text.split(separator: "\n").count) line(s)")
        }
        try require(first < second, "lines came back out of order")

        let payload = "gustyshot-self-test"
        guard let code = qrCode(payload) else { throw Failure("couldn't draw the test QR code") }
        let codeResult = try await TextRecognizer.recognize(in: code)
        try require(codeResult.barcodes.contains(payload), "QR code wasn't decoded")
        return "2 lines in reading order, QR code decoded"
    }

    private static func checkAnnotationRenderer() throws -> String {
        guard let base = testPattern(width: 400, height: 240) else { throw Failure("couldn't draw the base image") }
        let capture = Capture(image: base, scale: 2, kind: .area)   // 200×120 pt
        var style = AnnotationStyle()
        style.lineWidth = 6
        var document = AnnotationDocument(capture: capture, annotations: [
            .arrow(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 150, y: 90), style: style),
            .region(.rectangle, CGRect(x: 10, y: 10, width: 60, height: 40), style: style),
            .region(.pixelate, CGRect(x: 120, y: 10, width: 70, height: 50)),
            .step(at: CGPoint(x: 40, y: 90), style: style),
        ])
        guard let annotated = AnnotationRenderer.render(document) else { throw Failure("render returned nil") }
        try require(annotated.width == 400 && annotated.height == 240,
                    "annotated image is \(annotated.width)×\(annotated.height), expected 400×240")
        guard let before = ImageOps.rgbaBytes(base), let after = ImageOps.rgbaBytes(annotated) else {
            throw Failure("couldn't read pixels")
        }
        // A plain loop: the equivalent one-expression reduce is slow for the type checker.
        let old = before.bytes, new = after.bytes
        var changed = 0
        for i in stride(from: 0, to: old.count, by: 4) {
            let same = old[i] == new[i] && old[i + 1] == new[i + 1] && old[i + 2] == new[i + 2]
            if !same { changed += 1 }
        }
        let fraction = Double(changed) / Double(400 * 240)
        try require(fraction > 0.03, "annotations changed only \(changed) pixels")

        document.cropRect = CGRect(x: 0, y: 0, width: 100, height: 60)
        document.backdrop = BackdropSettings(isEnabled: true)
        let expected = AnnotationRenderer.outputPixelSize(of: document)
        guard let framed = AnnotationRenderer.render(document) else { throw Failure("render with crop + backdrop returned nil") }
        try require(CGFloat(framed.width) == expected.width && CGFloat(framed.height) == expected.height,
                    "framed image is \(framed.width)×\(framed.height), expected \(Int(expected.width))×\(Int(expected.height))")
        try require(framed.width > 200 && framed.height > 120, "backdrop didn't add padding")
        return String(format: "4 annotations changed %.0f%% of pixels; crop + backdrop → %d×%d", fraction * 100, framed.width, framed.height)
    }

    private static func hasEntitlement(_ key: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return (SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool) ?? false
    }

    private static func checkSandbox() throws -> String {
        let entitled = hasEntitlement("com.apple.security.app-sandbox")
        let active = AppInfo.isSandboxed
        let network = ["com.apple.security.network.client", "com.apple.security.network.server"].filter(hasEntitlement)
        try require(network.isEmpty, "network entitlement present: \(network.joined(separator: ", "))")
        try require(entitled == active, entitled
                    ? "sandbox entitlement present but no sandbox container is active"
                    : "a sandbox container is active without the entitlement")
        return active
            ? "on (container active), no network entitlement"
            : "off (unsandboxed development build), no network entitlement"
    }

    private static func checkSaveFolder() throws -> String {
        let fm = FileManager.default
        let folder = SaveLocation.defaultFolder
        let existed = fm.fileExists(atPath: folder.path)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let probe = folder.appendingPathComponent(".GustyShot-self-test-\(UUID().uuidString)")
        do {
            try Data("GustyShot".utf8).write(to: probe, options: .atomic)
        } catch {
            throw Failure("can't write to \(SaveLocation.displayPath(folder)): \(error.localizedDescription)")
        }
        try fm.removeItem(at: probe)
        try require(!fm.fileExists(atPath: probe.path), "probe file couldn't be deleted")
        // Leave no trace: remove the folder again if this check created it and it's still empty.
        if !existed, (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? fm.removeItem(at: folder)
        }
        return "\(SaveLocation.displayPath(folder)) (create + delete a file)"
    }

    /// Informational: can the sandboxed app read macOS's own shortcuts (used to tell people when
    /// the built-in ⇧⌘3/4/5 still need turning off)? Unreadable is not a failure — the UI then
    /// just asks the user to check.
    private static func checkSystemShortcuts() throws -> String {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let entries = array?.takeRetainedValue() as? [[String: Any]], !entries.isEmpty else {
            return "not readable here, so the app asks the user to check Keyboard Shortcuts"
        }
        let cmdShift = cmdKey | shiftKey
        let mask = cmdKey | shiftKey | optionKey | controlKey
        let busy = [(kVK_ANSI_3, "⇧⌘3"), (kVK_ANSI_4, "⇧⌘4"), (kVK_ANSI_5, "⇧⌘5")].filter { code, _ in
            entries.contains { e in
                (e[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                    && (e[kHISymbolicHotKeyCode as String] as? Int) == code
                    && ((e[kHISymbolicHotKeyModifiers as String] as? Int) ?? 0) & mask == cmdShift
            }
        }.map(\.1)
        return "readable (\(entries.count) system shortcuts); macOS Screenshot uses " + (busy.isEmpty ? "none of ⇧⌘3/4/5" : busy.joined(separator: ", "))
    }

    /// Informational: where this Mac's setup stands (welcome seen, permission, capture shortcuts).
    private static func checkSetupState() throws -> String {
        let shortcuts = [HotkeyAction.captureFullscreen, .captureArea, .recordScreen]
            .map { "\($0.title) \(Prefs.hotkey(for: $0)?.displayString ?? "none")" }
            .joined(separator: ", ")
        return "welcome \(Prefs.hasCompletedOnboarding ? "completed" : "not completed"); "
            + "Screen Recording \(CGPreflightScreenCaptureAccess() ? "allowed" : "not allowed"); \(shortcuts)"
    }
}
