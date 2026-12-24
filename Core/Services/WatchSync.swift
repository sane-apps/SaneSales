import Foundation

/// What the iPhone sends its Apple Watch: the same small sales summary the widgets read.
/// App groups stop at the device, so without this the watch has nothing to show.
enum WatchSyncPayload {
    static let snapshotKey = "sales_snapshot"
    static let clearedKey = "sales_cleared"

    /// No summary means every store was disconnected, so the watch must forget its copy too.
    static func context(defaults: UserDefaults = SharedStore.userDefaults()) -> [String: Any] {
        guard let data = defaults.data(forKey: SharedStore.salesSnapshotKey) else { return [clearedKey: true] }
        return [snapshotKey: data]
    }

    /// Saves what arrived. Returns false, and changes nothing, when the message is not one of ours.
    @discardableResult
    static func store(_ context: [String: Any], defaults: UserDefaults = SharedStore.userDefaults()) -> Bool {
        if context[clearedKey] as? Bool == true {
            SharedStore.clearSharedSalesData(defaults: defaults)
            return true
        }
        guard let data = context[snapshotKey] as? Data,
              let snapshot = try? JSONDecoder().decode(SharedSalesSnapshot.self, from: data)
        else { return false }
        defaults.set(data, forKey: SharedStore.salesSnapshotKey)
        defaults.set(snapshot.lastUpdated.timeIntervalSince1970, forKey: SharedStore.cacheLastUpdatedKey)
        return true
    }
}

#if os(iOS) || os(watchOS)
    import WatchConnectivity
    import WidgetKit

    final class WatchSync: NSObject, WCSessionDelegate, Sendable {
        static let shared = WatchSync()
        static let didReceive = Notification.Name("SaneSalesWatchSyncDidReceive")

        /// Call once at launch, on both devices.
        func start() {
            guard WCSession.isSupported() else { return }
            WCSession.default.delegate = self
            WCSession.default.activate()
        }

        /// Only the newest summary matters, and iOS delivers it even when the watch is asleep.
        func sendLatest() {
            #if os(iOS)
                guard WCSession.isSupported() else { return }
                let session = WCSession.default
                guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
                try? session.updateApplicationContext(WatchSyncPayload.context())
            #endif
        }

        func session(
            _ session: WCSession,
            activationDidCompleteWith state: WCSessionActivationState,
            error _: Error?
        ) {
            guard state == .activated else { return }
            #if os(iOS)
                sendLatest()
            #else
                receive(session.receivedApplicationContext)
            #endif
        }

        #if os(iOS)
            func sessionDidBecomeInactive(_: WCSession) {}

            /// The owner moved to another watch; connect to that one.
            func sessionDidDeactivate(_ session: WCSession) {
                session.activate()
            }

            func sessionWatchStateDidChange(_: WCSession) {
                sendLatest()
            }
        #else
            func session(_: WCSession, didReceiveApplicationContext context: [String: Any]) {
                receive(context)
            }

            private func receive(_ context: [String: Any]) {
                guard WatchSyncPayload.store(context) else { return }
                WidgetCenter.shared.reloadAllTimelines()
                NotificationCenter.default.post(name: Self.didReceive, object: nil)
            }
        #endif
    }
#endif
