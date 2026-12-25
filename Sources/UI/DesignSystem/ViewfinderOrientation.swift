import Foundation

/// Orientation of the Stage 8 viewfinder chrome.
///
/// `landscape` activates automatically whenever the live preview is wider than it is tall.
enum ViewfinderOrientation: String, Sendable, Equatable {
    case portrait
    case landscape
}
