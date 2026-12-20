import UIKit

// Light tap feedback for the store's buttons, matching the App Store's feel:
// a soft tick when a pill is pressed, a success pulse when an action lands.
enum Haptics {
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
