import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Sami" in the share sheet: takes the shared media into the App Group and
/// opens the app, where it is optimized and saved. See ``ShareInbox``.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let model = ShareModel()
    private var work: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareStatusView(
            model: model,
            open: { [weak self] in self?.openSami() },
            close: { [weak self] in self?.close() }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        work = Task { [weak self] in
            guard let self else { return }
            await model.stage(providers, into: ShareInbox.shared)
            guard !Task.isCancelled else { return }
            // With nothing left behind, there is nothing to read here.
            if case .ready(_, let missed) = model.state, missed == 0 { openSami() }
        }
    }

    /// Asks the system to bring Sami up.
    ///
    /// iOS offers a share extension no supported call for this
    /// (`NSExtensionContext.open` answers only for widgets), so it goes through
    /// the application object on the responder chain. If that ever stops
    /// working, the files are already waiting and the sheet says to open Sami.
    private func openSami() {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(ShareInbox.openURL, options: [:]) { [weak self] opened in
                    Task { @MainActor in
                        if opened { self?.finish() } else { self?.model.couldNotOpen = true }
                    }
                }
                return
            }
            responder = current.next
        }
        model.couldNotOpen = true
    }

    private func close() {
        work?.cancel()
        if case .ready = model.state {
            finish()
        } else {
            model.discard()
            extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
