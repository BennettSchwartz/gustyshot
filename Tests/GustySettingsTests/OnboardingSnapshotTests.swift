import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import GustySettings

/// Renders every welcome step without animation, in light and dark mode. Catches layout that
/// doesn't fit the fixed window; set GUSTY_SNAPSHOT_DIR to also write PNGs for a visual check.
@MainActor
@Suite(.serialized) struct OnboardingSnapshotTests {
    @Test(arguments: OnboardingFlow.Step.allCases)
    func rendersStep(_ step: OnboardingFlow.Step) throws {
        OnboardingMotion.forceStatic = true
        defer { OnboardingMotion.forceStatic = false }
        for scheme in [ColorScheme.light, .dark] {
            let flow = OnboardingFlow()
            flow.reset(to: step)
            // Liquid Glass can't render offscreen; a neutral fill stands in for the panel.
            let view = OnboardingView(access: ScreenRecordingAccessModel(), system: SystemScreenshotShortcuts(),
                                      flow: flow, onFinish: {})
                .background(scheme == .light ? Color(white: 0.93) : Color(white: 0.16))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let size = OnboardingWindowController.contentSize
            #expect(image.width == Int(size.width * 2) && image.height == Int(size.height * 2))

            if let dir = ProcessInfo.processInfo.environment["GUSTY_SNAPSHOT_DIR"] {
                let url = URL(fileURLWithPath: dir).appendingPathComponent("onboarding-\(step.rawValue)-\(scheme == .light ? "light" : "dark").png")
                let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(dest, image, nil)
                #expect(CGImageDestinationFinalize(dest))
            }
        }
    }
}
