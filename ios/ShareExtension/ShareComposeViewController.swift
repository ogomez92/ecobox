import UIKit
import SwiftUI
import Social

final class ShareComposeViewController: SLComposeServiceViewController {
    private let model = ShareModel()
    private var importTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()

        let host = UIHostingController(rootView: ShareRootView(model: self.model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: g.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: g.bottomAnchor)
        ])
        host.didMove(toParent: self)

        // Hide the default composer text area so our SwiftUI fills the sheet
        hideComposerTextViews(in: self.view)

        // Wire finish & cancel
        self.model.onFinish = { [weak self] in
            self?.importTask = nil
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        self.model.onCancelRequest = { [weak self] in
            self?.importTask?.cancel()
        }
    }

    private func hideComposerTextViews(in root: UIView) {
        if root is UITextView { root.isHidden = true }
        for sub in root.subviews { hideComposerTextViews(in: sub) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Start immediately; no need to press Post
        if importTask == nil {
            importTask = Task { [weak self] in
                guard let self, let ctx = self.extensionContext else { return }
                await self.model.beginImport(from: ctx)
            }
        }
    }

    // MARK: - SLComposeServiceViewController overrides
    override func isContentValid() -> Bool { true }
    override func didSelectPost() {
        // We already start automatically; just ensure completion when done
        // The model will call completeRequest on finish.
    }
    override func configurationItems() -> [Any]! { [] }
}
