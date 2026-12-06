import AppKit
import QuickLookUI

@MainActor
@objc(PreviewController)
final class PreviewController: NSViewController, QLPreviewingController {
    override func loadView() { view = PlayerView(persistent: false) }

    nonisolated func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async {
            self.preferredContentSize = NSSize(width: 1000, height: 660)
            (self.view as? PlayerView)?.load(url, bundle: Bundle(for: Self.self))
            handler(nil)
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        (view as? PlayerView)?.dispose()
    }
}
