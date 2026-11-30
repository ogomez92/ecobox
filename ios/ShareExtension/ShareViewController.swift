 import UIKit
import SwiftUI

final class ShareViewController: UIHostingController<ShareRootView> {
    private let viewModel: ShareModel
    private var importTask: Task<Void, Never>?
    init() {
        let model = ShareModel()
        self.viewModel = model
        let view = ShareRootView(model: model)
        super.init(rootView: view)
        self.viewModel.onFinish = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
            self?.importTask = nil
        }
        self.viewModel.onCancelRequest = { [weak self] in self?.importTask?.cancel() }
    }

    @MainActor @available(*, unavailable)
    required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        importTask = Task { await startImport() }
    }

    private func startImport() async {
        guard let context = self.extensionContext else { return }
        await viewModel.beginImport(from: context)
    }
}
