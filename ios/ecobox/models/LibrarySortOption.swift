import Foundation

/// How a library listing (local or remote, iPhone or Apple Watch) is ordered. The raw
/// values double as the localization keys and the persisted `sortOption` default.
nonisolated enum LibrarySortOption: String, CaseIterable, Sendable {
    case name = "Name A-Z"
    case duration = "Duration"
    case recentlyPlayed = "Recently Played"

    /// For the segmented control: a third of an iPhone's width can't hold the full name
    /// of `recentlyPlayed`.
    var shortTitle: String {
        self == .recentlyPlayed
            ? NSLocalizedString("Recientes", comment: "recents title")
            : NSLocalizedString(rawValue, comment: "sort option")
    }
}
