import SwiftUI
import UIKit

/// One picker for everything (IPA, .p12, .mobileprovision, .dylib).
///
/// Why not .fileImporter: it needs exact UTTypes. Types made with UTType(filenameExtension:) for
/// extensions iOS doesn't know become "dynamic" types that gray the file out in Files, and several
/// .fileImporter modifiers in one view hierarchy silently fight each other.
/// This picker accepts [.item] (every file stays tappable) and asCopy: true (iOS copies the file into
/// the app's inbox first, so there's no security-scoped URL to get wrong). The caller checks the
/// file type afterwards and shows a clear message.
struct DocumentPicker: UIViewControllerRepresentable {
    var allowsMultiple = false
    var onPick: ([URL]) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        vc.allowsMultipleSelection = allowsMultiple
        vc.shouldShowFileExtensions = true
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DocumentPicker
        init(_ p: DocumentPicker) { parent = p }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { parent.onPick(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { parent.onCancel() }
    }
}

/// "Save to Files" for an existing file.
struct ExportPicker: UIViewControllerRepresentable {
    let url: URL
    var onDone: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDone: () -> Void
        init(_ d: @escaping () -> Void) { onDone = d }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onDone() }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onDone() }
    }
}

/// Identifies what the single picker sheet is picking.
struct PickRequest: Identifiable {
    let id = UUID()
    let kind: PickKind
}

enum PickedFile {
    struct Rejected: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Checks the file type and moves the picked copy into a private temp folder.
    static func accept(_ url: URL, as kind: PickKind) throws -> URL {
        if let problem = kind.validationError(forFileName: url.lastPathComponent) { throw Rejected(message: problem) }
        return try Storage.adopt(url)
    }
}
