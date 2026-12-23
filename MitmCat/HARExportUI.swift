import UIKit

extension UIViewController {
    /// Warns about secrets, writes the file in the background and opens the share sheet.
    func exportHAR(_ captures: [Capture], toast: ToastPresenter, barItem: UIBarButtonItem? = nil, sourceView: UIView? = nil) {
        guard !captures.isEmpty else { return }
        let count = captures.count == 1 ? "1 request" : "\(captures.count) requests"
        let alert = UIAlertController(
            title: "Export \(count) as HAR?",
            message: "The file includes cookies, tokens and full bodies. Share it only with people you trust.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Export", style: .default) { [weak self] _ in
            toast.show("Preparing HAR…")
            Task { @MainActor in
                do {
                    let url = try await Task.detached(priority: .userInitiated) {
                        try Self.writeTemporaryHAR(captures)
                    }.value
                    self?.shareTemporaryFile(url, barItem: barItem, sourceView: sourceView)
                } catch {
                    toast.show("Export failed: \(error.localizedDescription)")
                }
            }
        })
        present(alert, animated: true)
    }

    /// Copies the complete decoded body, or base64 for binary data.
    func copyBody(of capture: Capture, side: BodySide, label: String, toast: ToastPresenter) {
        Task { @MainActor in
            let text = await Task.detached(priority: .userInitiated) { () -> String in
                let body = BodyLoader.load(capture, side: side)
                return body.text ?? body.data.base64EncodedString()
            }.value
            toast.copy(text, label: label)
        }
    }

    nonisolated private static func writeTemporaryHAR(_ captures: [Capture]) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("har-export", isDirectory: true)
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(HARExporter.fileName())
        do {
            try HARExporter.write(captures, to: url)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
        return url
    }

    private func shareTemporaryFile(_ url: URL, barItem: UIBarButtonItem?, sourceView: UIView?) {
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.completionWithItemsHandler = { type, completed, _, _ in
            // Cancelling one destination leaves the sheet open, so keep the file then.
            if completed || type == nil {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if let popover = activity.popoverPresentationController {
            if let barItem {
                popover.barButtonItem = barItem
            } else {
                let source: UIView = sourceView ?? view
                popover.sourceView = source
                popover.sourceRect = source.bounds
            }
        }
        present(activity, animated: true)
    }
}
