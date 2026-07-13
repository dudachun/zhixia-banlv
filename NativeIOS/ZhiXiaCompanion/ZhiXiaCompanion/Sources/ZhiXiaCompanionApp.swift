import SwiftUI

@main
struct ZhiXiaCompanionApp: App {
    @UIApplicationDelegateAdaptor(ZhiXiaNotificationDelegate.self) private var notificationDelegate
    @StateObject private var store = CompanionStore.makeLaunchStore()
    @StateObject private var membershipStore = MembershipStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(membershipStore)
                .task {
                    await membershipStore.start()
                    store.syncBackendSnapshot(
                        activeProductID: membershipStore.activeProductID,
                        membershipLabel: membershipStore.membershipLabel
                    )
                }
                .onChange(of: membershipStore.activeProductID) { _, activeProductID in
                    store.syncBackendSnapshot(
                        activeProductID: activeProductID,
                        membershipLabel: membershipStore.membershipLabel
                    )
                }
                .onChange(of: membershipStore.latestPurchaseEvent) { _, purchaseEvent in
                    guard let purchaseEvent else { return }
                    store.recordMembershipPurchase(
                        purchaseEvent,
                        membershipLabel: membershipStore.membershipLabel
                    )
                }
        }
    }
}

private extension CompanionStore {
    static func makeLaunchStore() -> CompanionStore {
        if ProcessInfo.processInfo.arguments.contains("-useAppStoreDemoData") {
            return .previewConfigured
        }

        if ProcessInfo.processInfo.arguments.contains("-openIntroAlbumForVisualCheck") {
            return CompanionStore(
                automaticallyWarmUpVoice: false,
                automaticallyScheduleProactiveMessages: false
            )
        }

        return CompanionStore()
    }
}
