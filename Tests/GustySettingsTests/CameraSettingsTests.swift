import AVFoundation
import Testing
@testable import GustySettings

@Suite struct CameraSettingsTests {
    private let builtIn = CameraChoice(id: "built-in", name: "Built-in Camera")
    private let external = CameraChoice(id: "external", name: "Desk Camera")

    @Test func defaultComesFirst() {
        let choices = CameraChoice.choices(connected: [builtIn, external], selected: "")
        #expect(choices == [CameraChoice.defaultChoice, builtIn, external])
        #expect(choices.first?.id == "")
        #expect(choices.first?.name == "Default")
    }

    @Test func connectedSelectionIsNotListedTwice() {
        let choices = CameraChoice.choices(connected: [builtIn, external], selected: external.id)
        #expect(choices.filter { $0.id == external.id }.count == 1)
        #expect(!choices.contains { $0.name == "Unavailable Camera" })
    }

    @Test func disconnectedSelectionStaysListed() {
        let choices = CameraChoice.choices(connected: [builtIn], selected: "gone")
        #expect(choices.map(\.id) == ["", builtIn.id, "gone"])
        #expect(choices.last?.name == "Unavailable Camera")
    }

    @Test func noCamerasStillOffersDefault() {
        #expect(CameraChoice.choices(connected: [], selected: "") == [CameraChoice.defaultChoice])
    }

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
}
