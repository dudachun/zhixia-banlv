import SwiftUI

enum ZhiXiaLayout {
    static let referencePhoneWidth: CGFloat = 393
    static let referencePhoneHeight: CGFloat = 852

    static func contentWidth(for availableWidth: CGFloat) -> CGFloat {
        min(availableWidth, referencePhoneWidth)
    }

    static func contentHeight(for availableHeight: CGFloat) -> CGFloat {
        min(availableHeight, referencePhoneHeight)
    }
}

enum ZhiXiaTheme {
    static let listBackground = Color(red: 0.945, green: 0.952, blue: 0.96)
    static let chatBackground = Color(red: 0.985, green: 0.957, blue: 0.965)
    static let topBarBackground = Color(red: 0.985, green: 0.925, blue: 0.945)
    static let inputBarBackground = Color(red: 0.975, green: 0.92, blue: 0.94)
    static let cardBackground = Color.white
    static let textPrimary = Color.black.opacity(0.88)
    static let textSecondary = Color.black.opacity(0.48)
    static let placeholder = Color.black.opacity(0.25)
    static let separator = Color.black.opacity(0.08)
    static let accent = Color(red: 0.94, green: 0.28, blue: 0.49)
    static let callGreen = Color(red: 0.18, green: 0.82, blue: 0.34)
}

struct RootView: View {
    @EnvironmentObject private var store: CompanionStore

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("-openIntroAlbumForVisualCheck") {
                IntroAlbumView(persona: visualCheckPersona, nickname: "大城") {}
            } else if ProcessInfo.processInfo.arguments.contains("-openCallForVisualCheck") {
                MainMessengerView(startInChat: true, startInCall: true)
            } else if ProcessInfo.processInfo.arguments.contains("-openVideoCallForVisualCheck") {
                MainMessengerView(startInChat: true, startInVideoCall: true)
            } else {
                launchFlow
            }
        }
        .preferredColorScheme(.light)
        .tint(ZhiXiaTheme.accent)
    }

    private var visualCheckPersona: CompanionPersona {
        ProcessInfo.processInfo.arguments.contains("-openZhiDongForVisualCheck") ? .zhidong : .zhixia
    }

    @ViewBuilder
    private var launchFlow: some View {
        switch store.firstLaunchState.step {
        case .launchIntroVideo:
            LaunchIntroVideoView {
                store.markLaunchVideoWatched()
            }
        case .phoneLogin:
            PhoneLoginView()
        case .onboarding:
            OnboardingView()
        case .main:
            MainMessengerView(
                startInChat: ProcessInfo.processInfo.arguments.contains("-openChatForVisualCheck"),
                startInCall: false
            )
        }
    }
}

#Preview("Onboarding - iPhone 16", traits: .fixedLayout(width: 393, height: 852)) {
    RootView()
        .environmentObject(
            CompanionStore(
                storage: LocalStorage(defaults: .previewEmpty),
                automaticallyWarmUpVoice: false,
                automaticallyScheduleProactiveMessages: false
            )
        )
}

#Preview("Messenger - iPhone 16", traits: .fixedLayout(width: 393, height: 852)) {
    MainMessengerView()
        .environmentObject(CompanionStore.previewConfigured)
}

extension UserDefaults {
    static let previewEmpty = UserDefaults(suiteName: "preview.empty.zhixia")!
    static let previewConfigured = UserDefaults(suiteName: "preview.configured.zhixia")!
}

extension CompanionStore {
    static var previewConfigured: CompanionStore {
        let defaults = UserDefaults.previewConfigured
        defaults.removePersistentDomain(forName: "preview.configured.zhixia")
        let storage = LocalStorage(defaults: defaults)
        storage.saveProfile(UserProfile(nickname: "大城", avatarID: "sky"))
        storage.saveAuthSession(AuthSession(phoneNumber: "13800138000", loggedInAt: Date()))
        storage.saveHasWatchedLaunchVideo(true)
        storage.saveMessages(ChatMessage.previewMessages)
        storage.saveRelationshipProgress(RelationshipProgress(points: 188, dailyPoints: [:]))
        var memory = RelationshipMemory.empty
        memory.rememberOnboardingName("大城")
        memory.rememberIntroAlbum()
        memory.rememberFromUserText("今天有点累，想找个人安静说会儿话。")
        storage.saveRelationshipMemory(memory)
        return CompanionStore(
            storage: storage,
            automaticallyWarmUpVoice: false,
            automaticallyScheduleProactiveMessages: false
        )
    }
}
