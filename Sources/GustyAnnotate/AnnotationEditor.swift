import AppKit
import GustyCore

/// Entry point for the annotation editor.
@MainActor
public enum AnnotationEditor {
    /// Open editors. Each controller stays alive until its window closes.
    private static var controllers: Set<EditorWindowController> = []

    /// Opens a new editor window. `sourceURL` = saved file that "Save" overwrites (nil: Save creates a new file).
    public static func open(_ capture: Capture, sourceURL: URL?) {
        let controller = EditorWindowController(capture: capture, sourceURL: sourceURL)
        controllers.insert(controller)
        let captureID = capture.id
        controller.onClose = { [weak controller] in
            guard let controller else { return }
            var info: [String: Any] = [EditorCloseInfo.captureID: captureID, EditorCloseInfo.savedEdits: controller.savedEdits]
            if let url = controller.fileURL { info[EditorCloseInfo.fileURL] = url }
            NotificationCenter.default.post(name: .gustyEditorDidClose, object: nil, userInfo: info)
            // Let the window finish closing before releasing its controller.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = controllers.remove(controller) }
            }
        }
        controller.present()
    }

    /// True when any open editor has unsaved changes (e.g. to confirm before quitting), counting
    /// a crop frame that hasn't been applied yet.
    public static var hasUnsavedChanges: Bool {
        controllers.contains { $0.model.hasUnsavedChanges }
    }
}
