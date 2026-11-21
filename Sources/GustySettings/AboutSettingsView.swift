import AppKit
import GustyCore
import SwiftUI

/// About: icon, name, version and license.
struct AboutSettingsView: View {
    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 96, height: 96)
                        .accessibilityHidden(true)
                    Text(AppInfo.name)
                        .font(.title.weight(.semibold))
                    Text("Version \(AppInfo.version)")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }

            Section {
                LabeledContent("License") {
                    Text("MIT")
                }
            }
        }
        .formStyle(.grouped)
    }
}
