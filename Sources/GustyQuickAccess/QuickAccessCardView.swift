import AppKit
import GustyCore
import SwiftUI

/// Everything a card can do. Shared by the hover controls, the context menu and VoiceOver.
enum CardAction: Hashable, Identifiable {
    case copy
    case save
    case showInFinder
    case annotate
    case pin
    case exportGIF
    case play
    case close

    var id: Self { self }

    var title: String {
        switch self {
        case .copy: "Copy"
        case .save: "Save"
        case .showInFinder: "Show in Finder"
        case .annotate: "Annotate"
        case .pin: "Pin to Screen"
        case .exportGIF: "Export as GIF"
        case .play: "Play"
        case .close: "Close"
        }
    }

    var symbol: String {
        switch self {
        case .copy: "doc.on.doc"
        case .save: "square.and.arrow.down"
        case .showInFinder: "folder"
        case .annotate: "pencil.tip.crop.circle"
        case .pin: "pin"
        case .exportGIF: "photo.stack"
        case .play: "play.fill"
        case .close: "xmark"
        }
    }

    var help: String {
        switch self {
        case .copy: "Copy to the clipboard"
        case .save: "Save to your captures folder"
        case .showInFinder: "Show the saved file in Finder"
        case .annotate: "Open in the annotation editor"
        case .pin: "Pin above other windows"
        case .exportGIF: "Export as an animated GIF"
        case .play: "Play the recording"
        case .close: "Close"
        }
    }
}

@MainActor
final class QuickAccessCardModel: ObservableObject {
    enum Kind: Equatable {
        case screenshot
        case recording(duration: TimeInterval)
    }

    let kind: Kind
    /// Aspect-fit size of the thumbnail in points.
    let thumbnailSize: CGSize
    let accessibilityLabel: String

    @Published var image: NSImage?
    @Published var isHovered = false
    /// The card's panel is key (keyboard focus).
    @Published var isFocused = false
    @Published var isSaved: Bool
    /// Non-nil while a long action runs (shown on the card with a spinner).
    @Published var busyMessage: String?

    init(kind: Kind, thumbnailSize: CGSize, image: NSImage?, isSaved: Bool, accessibilityLabel: String) {
        self.kind = kind
        self.thumbnailSize = thumbnailSize
        self.image = image
        self.isSaved = isSaved
        self.accessibilityLabel = accessibilityLabel
    }

    var isRecording: Bool {
        if case .recording = kind { return true }
        return false
    }

    /// The labelled buttons in the middle of the card.
    var primaryActions: [CardAction] { [.copy, isSaved ? .showInFinder : .save] }

    /// The small icon buttons along the bottom edge.
    var secondaryActions: [CardAction] { isRecording ? [.play, .exportGIF] : [.annotate, .pin] }

    /// What clicking the card (outside its buttons) and VoiceOver's default action do.
    var defaultAction: CardAction { isRecording ? .play : .annotate }

    var allActions: [CardAction] { primaryActions + secondaryActions + [.close] }

    /// The glass controls show while the pointer is over the card or it has keyboard focus.
    var showsControls: Bool { (isHovered || isFocused) && busyMessage == nil }
}

/// The visual card: a Liquid Glass plate, the unfrosted thumbnail on top of it, the AppKit
/// interaction surface, and glass controls that appear on hover.
struct QuickAccessCardView: View {
    @ObservedObject var model: QuickAccessCardModel
    let surface: CardInteractionSurface
    let perform: (CardAction) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var plateSize: CGSize { QuickAccessMetrics.plateSize(for: model.thumbnailSize) }
    private var plateShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: QuickAccessMetrics.plateCornerRadius, style: .continuous)
    }

    var body: some View {
        ZStack {
            // The glass plate is a sibling *behind* the image, so the screenshot itself is never
            // frosted or tinted.
            GlassEffectContainer {
                Color.clear
                    .frame(width: plateSize.width, height: plateSize.height)
                    .glassEffect(.regular, in: plateShape)
            }

            imageWell
            thumbnail

            CardInteractionSurfaceHost(surface: surface)
                .frame(width: plateSize.width, height: plateSize.height)

            if case .recording(let duration) = model.kind, !model.showsControls, model.busyMessage == nil {
                RecordingBadges(duration: duration)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if model.showsControls {
                CardControls(model: model, perform: perform)
                    .transition(.opacity)
            }

            if let message = model.busyMessage {
                BusyBadge(message: message)
                    .transition(.opacity)
            }
        }
        .frame(width: plateSize.width, height: plateSize.height)
        .overlay {
            // Shows which card has keyboard focus.
            if model.isFocused {
                plateShape
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .padding(QuickAccessMetrics.panelPadding)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.showsControls)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.busyMessage)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.accessibilityLabel)
        .accessibilityValue(model.busyMessage ?? (model.isSaved ? "Saved" : "Not saved"))
        .accessibilityAddTraits(.isImage)
        .accessibilityAction { perform(model.defaultAction) }
        .accessibilityActions {
            ForEach(model.allActions) { action in
                Button(action.title) { perform(action) }
            }
        }
    }

    /// An opaque well filling the whole image area. Tall or wide captures are letterboxed inside
    /// it, so without the well the glass controls would sit on the glass plate (glass on glass).
    private var imageWell: some View {
        let area = QuickAccessMetrics.imageAreaSize(for: model.thumbnailSize)
        return RoundedRectangle(cornerRadius: QuickAccessMetrics.imageCornerRadius, style: .continuous)
            .fill(Color(nsColor: .underPageBackgroundColor))
            .frame(width: area.width, height: area.height)
            .allowsHitTesting(false)
    }

    private var thumbnail: some View {
        let size = model.thumbnailSize
        return Group {
            if let image = model.image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: model.isRecording ? "film" : "photo")
                        .font(.largeTitle)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: QuickAccessMetrics.thumbnailCornerRadius(for: size), style: .continuous))
        .allowsHitTesting(false)
    }
}

/// Glass controls shown while the pointer is over a card.
private struct CardControls: View {
    @ObservedObject var model: QuickAccessCardModel
    let perform: (CardAction) -> Void

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ZStack {
                VStack(spacing: 6) {
                    ForEach(model.primaryActions) { action in
                        Button {
                            perform(action)
                        } label: {
                            Label(action.title, systemImage: action.symbol)
                                .labelStyle(.titleAndIcon)
                                .frame(minWidth: 92)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .help(action.help)
                    }
                }

                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        iconButton(.close)
                        Spacer(minLength: 0)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        ForEach(model.secondaryActions) { action in
                            iconButton(action)
                        }
                    }
                }
                .padding(QuickAccessMetrics.plateInset)
            }
        }
    }

    private func iconButton(_ action: CardAction) -> some View {
        Button {
            perform(action)
        } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 14, height: 14)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help(action.help)
        .accessibilityLabel(action.title)
    }
}

/// Play badge and duration shown on recording thumbnails when not hovered.
private struct RecordingBadges: View {
    let duration: TimeInterval

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            ZStack {
                Image(systemName: "play.fill")
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .glassEffect(.regular, in: .circle)

                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        Text(QuickAccessText.duration(duration))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .glassEffect(.regular, in: .capsule)
                    }
                }
                .padding(QuickAccessMetrics.plateInset + 4)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct BusyBadge: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(message)
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityHidden(true)
    }
}
