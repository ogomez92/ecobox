import Foundation
import Combine

/// In-memory debug mode flag. Not persisted - resets when app closes.
/// Enable by tapping the storage footer in MediaExplorer.
@MainActor
final class DebugMode: ObservableObject {
    static let shared = DebugMode()

    @Published private(set) var isEnabled: Bool = false

    private init() {}

    func enable() {
        isEnabled = true
    }
}
