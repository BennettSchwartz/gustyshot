import AVFoundation
import Testing
@testable import GustySettings

/// The camera permission the Privacy pane shows.
@Suite struct CameraSettingsTests {
    @Test func permissionMapsEveryStatus() {
        #expect(CameraPermission.from(.authorized) == .granted)
        #expect(CameraPermission.from(.notDetermined) == .notDetermined)
        #expect(CameraPermission.from(.denied) == .denied)
        #expect(CameraPermission.from(.restricted) == .denied)
    }

    @Test func permissionDescriptionsAreShort() {
        let descriptions = [CameraPermission.notDetermined, .granted, .denied].map(\.description)
        #expect(descriptions == ["Not asked yet", "Allowed", "Not allowed"])
        #expect(descriptions.allSatisfy { !$0.contains("\u{2014}") })
    }

    @Test func systemSettingsLinkOpensCameraPrivacy() {
        #expect(SystemSettingsLink.camera.hasSuffix("Privacy_Camera"))
    }

    @Test func systemSettingsLinkOpensMicrophonePrivacy() {
        #expect(SystemSettingsLink.microphone.hasSuffix("Privacy_Microphone"))
    }
}
