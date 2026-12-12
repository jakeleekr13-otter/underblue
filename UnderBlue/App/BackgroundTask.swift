import Foundation
#if os(iOS)
import UIKit
#endif

/// Asks the system for extra time to finish a save or export when the app leaves the screen.
/// iOS grants a short background window. macOS does not suspend a running app, so it needs nothing.
/// A class, so the expiration handler can end the same task it began.
@MainActor
final class BackgroundTask {
    #if os(iOS)
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    #endif

    /// `onExpire` runs when the system is about to end the extra time. The task ends right after it, before the
    /// handler returns: iOS ends an app that still holds the task then, and the work it cancels (a photo render,
    /// a Photos save) can take seconds to unwind.
    func begin(_ name: String, onExpire: @escaping @MainActor @Sendable () -> Void) {
        #if os(iOS)
        end()
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                onExpire()
                self?.end()
            }
        }
        #endif
    }

    func end() {
        #if os(iOS)
        if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier); identifier = .invalid }
        #endif
    }
}
