import SwiftUI
import StoreKit

struct MainMessengerView: View {
    let startInChat: Bool
    let startInCall: Bool
    let startInVideoCall: Bool

    init(startInChat: Bool = false, startInCall: Bool = false, startInVideoCall: Bool = false) {
        self.startInChat = startInChat
        self.startInCall = startInCall
        self.startInVideoCall = startInVideoCall
    }

    var body: some View {
        MainTabShellView(
            startInChat: startInChat,
            startInCall: startInCall,
            startInVideoCall: startInVideoCall
        )
    }
}

struct MainTabShellView: View {
    @EnvironmentObject private var store: CompanionStore
    @EnvironmentObject private var membershipStore: MembershipStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .messages
    @State private var messagesPath: [AppRoute] = []
    @State private var activeVideoCallSession: VideoCallSessionController?
    @State private var isPreparingVideoCall = false
    @State private var videoCallPreparationTask: Task<Void, Never>?
    @State private var isAIDataSharingConsentPresented = false

    init(startInChat: Bool = false, startInCall: Bool = false, startInVideoCall: Bool = false) {
        _messagesPath = State(initialValue: startInVideoCall ? [.chat, .videoCall] : startInCall ? [.chat, .call] : startInChat ? [.chat] : [])
        _activeVideoCallSession = State(initialValue: startInVideoCall ? VideoCallSessionController() : nil)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack(path: $messagesPath) {
                ConversationListView {
                    messagesPath.append(.chat)
                }
                .navigationDestination(for: AppRoute.self) { route in
                    switch route {
                    case .chat:
                        ChatView {
                            guard store.requireAIDataSharingConsent() else { return }
                            if membershipStore.isPremium {
                                messagesPath.append(.call)
                            } else {
                                membershipStore.presentPaywall(.voiceCall)
                            }
                        } openVideoCall: {
                            prepareAndOpenVideoCall()
                        }
                        .toolbar(.hidden, for: .tabBar)
                    case .call:
                        CallView {
                            messagesPath.removeAll { $0 == .call }
                            if messagesPath.isEmpty {
                                messagesPath = [.chat]
                            }
                        }
                        .toolbar(.hidden, for: .tabBar)
                    case .videoCall:
                        VideoCallView(videoSession: activeVideoCallSession) {
                            messagesPath.removeAll { $0 == .videoCall }
                            if messagesPath.isEmpty {
                                messagesPath = [.chat]
                            }
                            activeVideoCallSession = nil
                        }
                        .toolbar(.hidden, for: .tabBar)
                    }
                }
            }
            .tabItem {
                Label(AppTab.messages.title, systemImage: AppTab.messages.systemImageName)
            }
            .tag(AppTab.messages)

            NavigationStack {
                RecordsView()
            }
            .tabItem {
                Label(AppTab.records.title, systemImage: AppTab.records.systemImageName)
            }
            .tag(AppTab.records)

            NavigationStack {
                MineView()
            }
            .tabItem {
                Label(AppTab.mine.title, systemImage: AppTab.mine.systemImageName)
            }
            .tag(AppTab.mine)
        }
        .onAppear {
            store.activateProactiveMessaging()
            store.syncDueProactiveMessages()
            openPendingProactiveNotificationIfNeeded()
            presentAIDataSharingConsentIfNeeded()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            store.syncDueProactiveMessages()
            openPendingProactiveNotificationIfNeeded()
        }
        .onChange(of: store.shouldPresentAIDataSharingConsent) { _, shouldPresent in
            guard shouldPresent else { return }
            isAIDataSharingConsentPresented = true
            store.shouldPresentAIDataSharingConsent = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .zhiXiaProactiveNotificationTapped)) { notification in
            openProactiveNotification(userInfo: notification.userInfo ?? [:])
        }
        .overlay {
            if isPreparingVideoCall {
                PreparingVideoCallOverlay()
            }
        }
        .sheet(item: $membershipStore.presentedPaywallReason) { reason in
            NavigationStack {
                MembershipView(reason: reason)
            }
        }
        .sheet(isPresented: $isAIDataSharingConsentPresented) {
            AIDataSharingConsentView {
                store.acceptAIDataSharing()
                isAIDataSharingConsentPresented = false
            } onDecline: {
                isAIDataSharingConsentPresented = false
            }
            .interactiveDismissDisabled()
        }
    }

    private func presentAIDataSharingConsentIfNeeded() {
        guard store.profile.isConfigured, !store.hasAcceptedAIDataSharing else { return }
        isAIDataSharingConsentPresented = true
    }

    private func prepareAndOpenVideoCall() {
        guard store.requireAIDataSharingConsent() else { return }
        guard membershipStore.isPremium else {
            membershipStore.presentPaywall(.videoCall)
            return
        }
        guard store.currentPersona.id == .zhixia else {
            activeVideoCallSession = nil
            isPreparingVideoCall = false
            videoCallPreparationTask?.cancel()
            videoCallPreparationTask = nil
            return
        }
        guard !isPreparingVideoCall, !messagesPath.contains(.videoCall) else { return }

        let session = VideoCallSessionController()
        activeVideoCallSession = session
        isPreparingVideoCall = true
        videoCallPreparationTask?.cancel()

        videoCallPreparationTask = Task {
            await session.prepareForPresentation(store: store)

            await MainActor.run {
                guard !Task.isCancelled else { return }
                isPreparingVideoCall = false
                videoCallPreparationTask = nil
                selectedTab = .messages
                if !messagesPath.contains(.videoCall) {
                    messagesPath.append(.videoCall)
                }
            }
        }
    }

    private func openPendingProactiveNotificationIfNeeded() {
        guard let userInfo = ZhiXiaProactiveNotification.takePendingUserInfo() else { return }
        openProactiveNotification(userInfo: userInfo)
    }

    private func openProactiveNotification(userInfo: [AnyHashable: Any]) {
        guard store.acceptProactiveNotification(userInfo: userInfo) else { return }
        ZhiXiaProactiveNotification.clearPendingUserInfo()
        selectedTab = .messages
        messagesPath = [.chat]
    }
}

private struct PreparingVideoCallOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.36)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.08)

                Text("正在接通知夏...")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)

                Text("正在准备麦克风和语音连接")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

struct ConversationListView: View {
    @EnvironmentObject private var store: CompanionStore
    let openChat: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("消息")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Button(action: openChat) {
                HStack(spacing: 14) {
                    CompanionAvatar(size: 56)

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Text(store.currentPersona.displayName)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(ZhiXiaTheme.textPrimary)

                            Text(store.relationshipProgress.stage.title(for: store.currentPersona))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ZhiXiaTheme.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    ZhiXiaTheme.accent.opacity(0.11),
                                    in: Capsule()
                                )
                        }

                        Text(lastPreviewText)
                            .font(.system(size: 14))
                            .lineLimit(1)
                            .foregroundStyle(ZhiXiaTheme.textSecondary)
                    }

                    Spacer()

                    Text(lastMessageTime)
                        .font(.system(size: 12))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                }
                .padding(.horizontal, 14)
                .frame(height: 78)
                .background(ZhiXiaTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 14)
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth)
        .frame(maxWidth: .infinity)
        .background(ZhiXiaTheme.listBackground.ignoresSafeArea())
        .navigationBarHidden(true)
    }

    private var lastPreviewText: String {
        guard let message = store.messages.last else {
            return store.currentPersona.emptyPreviewText
        }

        if message.kind == .sticker {
            let sticker = ZhiXiaStickerID(rawValue: message.text) ?? .awkward
            return "[表情] \(sticker.title)"
        }

        guard message.speaker == .companion else {
            return message.text
        }

        let sanitized = SpeechTextSanitizer.removeStageDirections(from: message.text)
        return sanitized.isEmpty ? "我在。" : sanitized
    }

    private var lastMessageTime: String {
        guard let date = store.messages.last?.createdAt else { return "刚刚" }
        return date.formatted(date: .omitted, time: .shortened)
    }
}

    private struct AIDataSharingConsentView: View {
    @Environment(\.openURL) private var openURL
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("AI 与语音服务数据共享说明")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(ZhiXiaTheme.textPrimary)

                    Text("为了生成文字回复、语音回复和视频通话中的语音，知夏需要在你明确同意后，把必要内容通过知夏服务器发送给第三方 AI 和语音服务处理。")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 12) {
                    consentLine(
                        iconName: "text.bubble.fill",
                        title: "会发送什么",
                        body: "你输入的聊天文字、语音识别后的文字、必要对话上下文、昵称、当前角色、关系阶段、关系记忆摘要，以及生成语音所需的回复文本和语气参数。"
                    )
                    consentLine(
                        iconName: "network",
                        title: "发送给谁",
                        body: "生产模式下，内容会先发送到你自己的服务器代理，再按你的配置转发给 DeepSeek、MiniMax 或其他 AI/语音服务。手机号验证码由你配置的短信服务处理。"
                    )
                    consentLine(
                        iconName: "wand.and.stars",
                        title: "用途是什么",
                        body: "仅用于生成你的聊天回复、语音回复、通话式互动，以及维持必要的关系记忆连续性。"
                    )
                    consentLine(
                        iconName: "lock.shield.fill",
                        title: "你的选择",
                        body: "不同意时不会把聊天内容发送给 DeepSeek 或 MiniMax；文字聊天、语音通话和视频通话中的 AI 回复会暂停。你可以在“我的”页面撤回或重新同意。"
                    )
                }

                HStack(spacing: 14) {
                    Button("隐私政策") {
                        openURL(MembershipStore.privacyURL)
                    }
                    Button("服务条款") {
                        openURL(MembershipStore.termsURL)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.accent)

                VStack(spacing: 10) {
                    Button(action: onAccept) {
                        Text("同意并继续")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(ZhiXiaTheme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button(action: onDecline) {
                        Text("暂不同意")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ZhiXiaTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
            .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 18)

            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZhiXiaTheme.listBackground.ignoresSafeArea())
    }

    private func consentLine(iconName: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.accent)
                .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)
                Text(body)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct RecordsView: View {
    @EnvironmentObject private var store: CompanionStore

    private var records: [MomentRecord] {
        Array(MomentRecord.records(from: store.messages, persona: store.currentPersona).prefix(80))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("记录")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)
                    .padding(.top, 18)

                if records.isEmpty {
                    emptyState
                        .padding(.top, 80)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(records) { record in
                            MomentRecordRow(record: record)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
            .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ZhiXiaTheme.listBackground.ignoresSafeArea())
        .navigationBarHidden(true)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "book.closed")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.accent.opacity(0.78))

            Text("还没有记录")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(ZhiXiaTheme.textPrimary)

            Text("和\(store.currentPersona.displayName)聊天、通话之后，这里会留下你们的瞬间。")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(ZhiXiaTheme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(maxWidth: 270)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

private struct MomentRecordRow: View {
    let record: MomentRecord

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(iconColor.opacity(0.12))
                    .frame(width: 38, height: 38)

                Image(systemName: iconName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(iconColor)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(record.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ZhiXiaTheme.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(record.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                }

                Text(record.subtitle)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.black.opacity(0.62))
                    .lineLimit(2)
                    .lineSpacing(3)
            }
        }
        .padding(13)
        .background(ZhiXiaTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(ZhiXiaTheme.separator, lineWidth: 0.5)
        }
    }

    private var iconName: String {
        switch record.source {
        case .chat:
            "text.bubble.fill"
        case .call:
            "phone.fill"
        case .videoCall:
            "video.fill"
        case .sticker:
            "face.smiling"
        }
    }

    private var iconColor: Color {
        switch record.source {
        case .chat:
            ZhiXiaTheme.accent
        case .call:
            ZhiXiaTheme.callGreen
        case .videoCall:
            Color(red: 0.38, green: 0.45, blue: 0.92)
        case .sticker:
            Color(red: 0.95, green: 0.58, blue: 0.24)
        }
    }
}

struct MineView: View {
    @EnvironmentObject private var store: CompanionStore
    @EnvironmentObject private var membershipStore: MembershipStore
    @Environment(\.openURL) private var openURL
    @State private var isSignOutConfirmationPresented = false
    @State private var isDeleteAccountConfirmationPresented = false
    @State private var isRevokeAIConsentConfirmationPresented = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("我的")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)
                    .padding(.top, 18)

                profileHeader

                VStack(spacing: 10) {
                    infoRow(
                        iconName: "phone.fill",
                        title: "手机号",
                        value: store.authSession?.maskedPhoneNumber ?? "未登录"
                    )

                    infoRow(
                        iconName: "heart.fill",
                        title: "关系阶段",
                        value: store.relationshipProgress.stage.title(for: store.currentPersona)
                    )

                    infoRow(
                        iconName: "person.2.fill",
                        title: "当前角色",
                        value: store.currentPersona.displayName
                    )

                    infoRow(
                        iconName: "crown.fill",
                        title: "会员状态",
                        value: membershipStore.membershipLabel
                    )
                }

                VStack(spacing: 10) {
                    menuRow(iconName: "lock.fill", title: "账号与安全", value: "本机演示")

                    Button {
                        membershipStore.presentPaywall(.manual)
                    } label: {
                        menuRow(
                            iconName: "creditcard.fill",
                            title: "会员与充值",
                            value: membershipStore.isPremium ? "已开通" : "开通"
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        openURL(MembershipStore.privacyURL)
                    } label: {
                        menuRow(iconName: "hand.raised.fill", title: "隐私政策", value: "查看")
                    }
                    .buttonStyle(.plain)

                    Button {
                        if store.hasAcceptedAIDataSharing {
                            isRevokeAIConsentConfirmationPresented = true
                        } else {
                            store.requestAIDataSharingConsent()
                        }
                    } label: {
                        menuRow(
                            iconName: "sparkles",
                            title: "AI 数据共享",
                            value: store.hasAcceptedAIDataSharing ? "已同意" : "未同意"
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        openURL(MembershipStore.termsURL)
                    } label: {
                        menuRow(iconName: "doc.text.fill", title: "服务条款", value: "查看")
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        isSignOutConfirmationPresented = true
                    } label: {
                        menuRow(iconName: "rectangle.portrait.and.arrow.right", title: "退出登录", value: "退出")
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        isDeleteAccountConfirmationPresented = true
                    } label: {
                        menuRow(iconName: "trash.fill", title: "删除账号与数据", value: "删除")
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
            .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ZhiXiaTheme.listBackground.ignoresSafeArea())
        .navigationBarHidden(true)
        .alert("退出登录？", isPresented: $isSignOutConfirmationPresented) {
            Button("取消", role: .cancel) {}
            Button("退出登录", role: .destructive) {
                store.signOut()
            }
        } message: {
            Text("退出后会回到手机号登录页，本机聊天记录和关系记忆会保留。")
        }
        .alert("删除账号与数据？", isPresented: $isDeleteAccountConfirmationPresented) {
            Button("取消", role: .cancel) {}
            Button("确认删除", role: .destructive) {
                store.deleteAccountAndLocalData()
            }
        } message: {
            Text("这会删除本机手机号登录状态、昵称头像、聊天记录、关系记忆、通知计划，并请求服务器删除该账号的统计数据。此操作不能撤销。")
        }
        .alert("撤回 AI 数据共享同意？", isPresented: $isRevokeAIConsentConfirmationPresented) {
            Button("取消", role: .cancel) {}
            Button("撤回同意", role: .destructive) {
                store.revokeAIDataSharingConsent()
            }
        } message: {
            Text("撤回后，知夏不会把聊天内容发送给 DeepSeek 或 MiniMax。文字回复、语音通话和视频通话中的 AI 回复会暂停，直到你重新同意。")
        }
    }

    private var profileHeader: some View {
        HStack(spacing: 14) {
            UserAvatarView(profile: store.profile, size: 74)

            VStack(alignment: .leading, spacing: 6) {
                Text(store.profile.nickname.isEmpty ? "未命名" : store.profile.nickname)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)

                Text("正在和\(store.currentPersona.displayName)相处")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)
            }

            Spacer(minLength: 8)
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [
                    Color.white.opacity(0.96),
                    Color(red: 1.0, green: 0.94, blue: 0.97).opacity(0.92)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.8), lineWidth: 1)
        }
    }

    private func infoRow(iconName: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.accent)
                .frame(width: 28, height: 28)

            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.textPrimary)

            Spacer(minLength: 8)

            Text(value)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(ZhiXiaTheme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(ZhiXiaTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func menuRow(iconName: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.textPrimary.opacity(0.72))
                .frame(width: 28, height: 28)

            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.textPrimary)

            Spacer(minLength: 8)

            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ZhiXiaTheme.textSecondary)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.placeholder)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(ZhiXiaTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct MembershipView: View {
    @EnvironmentObject private var membershipStore: MembershipStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let reason: MembershipPaywallReason

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                entitlementPanel

                VStack(spacing: 10) {
                    membershipPlanRow(
                        productID: MembershipStore.monthlyProductID,
                        title: "月度会员",
                        fallbackPrice: "¥28/月",
                        badge: "灵活体验"
                    )

                    membershipPlanRow(
                        productID: MembershipStore.yearlyProductID,
                        title: "年度会员",
                        fallbackPrice: "¥198/年",
                        badge: "更划算"
                    )
                }

                subscriptionNotice

                if membershipStore.isLoadingProducts {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在从 App Store 获取价格")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ZhiXiaTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
                }

                if let statusMessage = membershipStore.statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                Button {
                    Task {
                        await membershipStore.restorePurchases()
                    }
                } label: {
                    Text("恢复购买")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .foregroundStyle(ZhiXiaTheme.accent)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                legalLinks
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 28)
            .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ZhiXiaTheme.listBackground.ignoresSafeArea())
        .navigationTitle("会员")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") {
                    dismiss()
                }
                .font(.system(size: 15, weight: .semibold))
            }
        }
        .task {
            await membershipStore.loadProducts()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(reason.title)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .foregroundStyle(ZhiXiaTheme.textPrimary)

            Text(reason.message)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(ZhiXiaTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var entitlementPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            entitlementLine("无限制继续文字聊天")
            entitlementLine("解锁语音通话")
            entitlementLine("解锁知夏视频通话")
            entitlementLine("未来会员专属功能")
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 1.0, green: 0.93, blue: 0.96),
                    Color(red: 0.95, green: 0.92, blue: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func entitlementLine(_ text: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.accent)
            Text(text)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.textPrimary)
        }
    }

    private var subscriptionNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("订阅说明")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(ZhiXiaTheme.textPrimary)

            Text("月度会员按月自动续期，年度会员按年自动续期。实际价格以 App Store 购买弹窗显示为准。")
            Text("你可以随时在 Apple ID 的订阅管理中取消自动续期；已购买用户可通过“恢复购买”恢复会员状态。")
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(ZhiXiaTheme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .background(Color.white.opacity(0.86), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func membershipPlanRow(
        productID: String,
        title: String,
        fallbackPrice: String,
        badge: String
    ) -> some View {
        let product = membershipStore.product(for: productID)
        let isActive = membershipStore.activeProductID == productID
        let price = product?.displayPrice ?? fallbackPrice

        return Button {
            guard let product else { return }
            Task {
                await membershipStore.purchase(product)
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(ZhiXiaTheme.textPrimary)

                        Text(badge)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(ZhiXiaTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(ZhiXiaTheme.accent.opacity(0.10), in: Capsule())
                    }

                    Text(isActive ? "当前会员" : "自动续期，可在 Apple ID 订阅中取消")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                }

                Spacer(minLength: 10)

                VStack(alignment: .trailing, spacing: 4) {
                    Text(price)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(ZhiXiaTheme.textPrimary)

                    Text(product == nil ? "待配置" : isActive ? "已开通" : "开通")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(product == nil ? ZhiXiaTheme.textSecondary : ZhiXiaTheme.accent)
                }
            }
            .padding(16)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isActive ? ZhiXiaTheme.accent.opacity(0.55) : Color.white.opacity(0.8), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(product == nil || isActive || membershipStore.isPurchasing)
    }

    private var legalLinks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("购买将通过 Apple App Store 完成。订阅会自动续期，除非你在当前周期结束前至少 24 小时关闭自动续订。")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ZhiXiaTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                Button("隐私政策") {
                    openURL(MembershipStore.privacyURL)
                }

                Button("服务条款") {
                    openURL(MembershipStore.termsURL)
                }

                Button("技术支持") {
                    openURL(MembershipStore.supportURL)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(ZhiXiaTheme.accent)
        }
    }
}
