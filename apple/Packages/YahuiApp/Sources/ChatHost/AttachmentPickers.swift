#if os(iOS)
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The pickers behind the message box's "+" on touch (the chat page's composer and ZeroKit's): Photo Library or
/// Choose Files over the top screen; each file picked comes back as its name, its type when known, and its bytes.
/// UI tests (YAHUI_UITEST_PICK): a picked image without the system's pickers.
@MainActor enum AttachmentPickers {
    /// `source`: `photos` or `files`.
    static func pick(_ source: String, add: @escaping @MainActor (_ name: String, _ mime: String?, _ data: Data) -> Void) {
        if ProcessInfo.processInfo.environment["YAHUI_UITEST_PICK"] != nil,
           let d = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFElEQVR4nGP8z8Dwn4GBgYGJAQoAHxcCAgfDZGYAAAAASUVORK5CYII=") {
            add(source == "photos" ? "Photo 1.png" : "picked.png", "image/png", d)
            return
        }
        guard let top = ChatWebController.topController() else { return }
        if source == "photos" {
            var config = PHPickerConfiguration()
            config.selectionLimit = 10
            config.filter = .images
            let picker = PHPickerViewController(configuration: config)
            let delegate = PhotoPickDelegate { items in for (n, m, d) in items { add(n, m, d) } }
            picker.delegate = delegate
            objc_setAssociatedObject(picker, &PhotoPickDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN)
            top.present(picker, animated: true)
        } else {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            picker.allowsMultipleSelection = true
            let delegate = DocumentPickDelegate { urls in
                for u in urls { if let d = try? Data(contentsOf: u) { add(u.lastPathComponent, nil, d) } }
            }
            picker.delegate = delegate
            objc_setAssociatedObject(picker, &DocumentPickDelegate.key, delegate, .OBJC_ASSOCIATION_RETAIN)
            top.present(picker, animated: true)
        }
    }
}

final class PhotoPickDelegate: NSObject, PHPickerViewControllerDelegate {
    nonisolated(unsafe) static var key = 0
    let done: @MainActor ([(String, String?, Data)]) -> Void
    init(_ done: @escaping @MainActor ([(String, String?, Data)]) -> Void) { self.done = done }
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        let done = self.done
        Task { @MainActor in
            var out: [(String, String?, Data)] = []
            for (i, r) in results.enumerated() {
                let p = r.itemProvider
                let type = p.registeredTypeIdentifiers.compactMap { UTType($0) }.first { $0.conforms(to: .image) } ?? .png
                let data: Data? = await withCheckedContinuation { c in
                    p.loadDataRepresentation(forTypeIdentifier: type.identifier) { d, _ in c.resume(returning: d) }
                }
                guard let data else { continue }
                let name = (p.suggestedName ?? "Photo \(i + 1)") + "." + (type.preferredFilenameExtension ?? "png")
                out.append((name, type.preferredMIMEType, data))
            }
            done(out)
        }
    }
}

final class DocumentPickDelegate: NSObject, UIDocumentPickerDelegate {
    nonisolated(unsafe) static var key = 0
    let done: @MainActor ([URL]) -> Void
    init(_ done: @escaping @MainActor ([URL]) -> Void) { self.done = done }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let done = self.done
        MainActor.assumeIsolated { done(urls) }
    }
}
#endif
