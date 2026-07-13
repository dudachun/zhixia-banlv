import Foundation
import SwiftUI
import AVFoundation
import UIKit
import UserNotifications
import StoreKit

struct CallSpeechResult {
    let userText: String
    let replyText: String
    let expression: CompanionExpression
    let audioDuration: TimeInterval
}

enum MembershipPaywallReason: String, Identifiable, Equatable {
    case manual
    case messageLimit
    case voiceCall
    case videoCall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual:
            return "知夏会员"
        case .messageLimit:
            return "免费聊天次数已用完"
        case .voiceCall:
            return "语音通话是会员功能"
        case .videoCall:
            return "视频通话是会员功能"
        }
    }

    var message: String {
        switch self {
        case .manual:
            return "开通会员后，可解锁更多聊天额度、语音通话、视频通话和后续会员功能。"
        case .messageLimit:
            return "非会员可体验 50 次文字聊天。开通会员后，可以继续和她聊天。"
        case .voiceCall:
            return "开通会员后，可以和她进行语音通话。"
        case .videoCall:
            return "开通会员后，可以和知夏进行视频通话。"
        }
    }
}

struct MembershipPurchaseTelemetry: Equatable {
    var transactionID: String
    var originalTransactionID: String
    var productID: String
    var displayPrice: String
    var purchasedAt: Date
    var expiresAt: Date?
}

struct BackendTelemetryService {
    func syncUser(_ payload: [String: Any]) async {
        await post(payload, to: "/api/app/users/sync")
    }

    func recordUsage(_ payload: [String: Any]) async {
        await post(payload, to: "/api/app/usage")
    }

    func recordPurchase(_ payload: [String: Any]) async {
        await post(payload, to: "/api/app/purchases")
    }

    func deleteUserData(_ payload: [String: Any]) async {
        await post(payload, to: "/api/app/users/delete")
    }

    private func post(_ payload: [String: Any], to path: String) async {
        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = endpoint(path: path, settings: .local) else {
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            _ = try await URLSession.shared.data(for: request)
        } catch {
            #if DEBUG
            print("Backend telemetry skipped: \(error)")
            #endif
        }
    }

    private func endpoint(path: String, settings: AppSettings) -> URL? {
        guard var components = URLComponents(url: settings.chatEndpoint, resolvingAgainstBaseURL: false) else {
            return nil
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }

    static func isoString(from date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

private enum BackendUsageEventType: String {
    case textMessage = "text_message"
    case companionReply = "companion_reply"
    case voiceCall = "voice_call"
    case videoCall = "video_call"
    case appOpen = "app_open"
}

@MainActor
final class CompanionStore: ObservableObject {
    @Published var profile: UserProfile
    @Published var messages: [ChatMessage]
    @Published var relationshipMemory: RelationshipMemory
    @Published var relationshipProgress: RelationshipProgress
    @Published var settings: AppSettings
    @Published var authSession: AuthSession?
    @Published var hasWatchedLaunchVideo: Bool
    @Published var hasAcceptedAIDataSharing: Bool
    @Published var shouldPresentAIDataSharingConsent = false
    @Published var isReplying = false
    @Published var errorMessage: String?
    @Published var voiceTipMessage: String?
    @Published var activeVoiceMessageID: UUID?
    @Published var loadingVoiceMessageID: UUID?
    @Published var stageCelebration: RelationshipStageCelebration?

    private let storage: LocalStorage
    private let chatService: MiniMaxChatService
    private let voicePlaybackService: VoicePlaybackService
    private let proactiveScheduler: ProactiveNotificationScheduler
    private let backendTelemetryService: BackendTelemetryService
    private let installID: String
    private var voiceAudioCache: [UUID: Data] = [:]
    private var voiceResetTask: Task<Void, Never>?
    private var voiceWarmupTask: Task<Void, Never>?
    private var proactiveScheduleTask: Task<Void, Never>?
    private var syncedMembershipProductID: String?
    private var syncedMembershipLabel: String?

    static let currentAIDataSharingConsentVersion = 2

    init(
        storage: LocalStorage = LocalStorage(),
        chatService: MiniMaxChatService = MiniMaxChatService(),
        voicePlaybackService: VoicePlaybackService = VoicePlaybackService(),
        proactiveScheduler: ProactiveNotificationScheduler = ProactiveNotificationScheduler(),
        backendTelemetryService: BackendTelemetryService = BackendTelemetryService(),
        automaticallyWarmUpVoice: Bool = true,
        automaticallyScheduleProactiveMessages: Bool = false
    ) {
        self.storage = storage
        self.chatService = chatService
        self.voicePlaybackService = voicePlaybackService
        self.proactiveScheduler = proactiveScheduler
        self.backendTelemetryService = backendTelemetryService
        self.installID = storage.loadOrCreateInstallID()
        self.profile = storage.loadProfile()
        self.messages = storage.loadMessages()
        self.relationshipMemory = storage.loadRelationshipMemory()
        self.relationshipProgress = storage.loadRelationshipProgress()
        self.settings = storage.loadSettings()
        self.authSession = storage.loadAuthSession()
        self.hasWatchedLaunchVideo = storage.loadHasWatchedLaunchVideo()
        self.hasAcceptedAIDataSharing = storage.loadHasAcceptedAIDataSharing(
            requiredVersion: Self.currentAIDataSharingConsentVersion
        )

        if profile.isConfigured && relationshipMemory.isEmpty {
            relationshipMemory.rememberOnboardingName(profile.nickname, persona: currentPersona)
            storage.saveRelationshipMemory(relationshipMemory)
        }

        if profile.isConfigured && messages.isEmpty {
            messages = [
                ChatMessage(
                    speaker: .companion,
                    text: String(format: currentPersona.firstMessageTemplate, profile.nickname)
                )
            ]
            storage.saveMessages(messages)
        }

        if automaticallyWarmUpVoice, hasAcceptedAIDataSharing {
            warmUpVoiceConnection()
        }

        if automaticallyScheduleProactiveMessages {
            activateProactiveMessaging()
        }

        syncBackendSnapshot()
        recordBackendUsage(eventType: .appOpen, amount: 1)
    }

    var isOnboardingRequired: Bool {
        !profile.isConfigured
    }

    var firstLaunchState: FirstLaunchState {
        FirstLaunchState(
            watchedVideo: hasWatchedLaunchVideo,
            authSession: authSession,
            profileConfigured: profile.isConfigured
        )
    }

    var currentPersona: CompanionPersona {
        profile.companionPersona
    }

    var userTextMessageCount: Int {
        messages.filter { $0.speaker == .user && $0.kind == .text }.count
    }

    var companionTextMessageCount: Int {
        messages.filter { $0.speaker == .companion && $0.kind == .text }.count
    }

    var voiceCallRecordCount: Int {
        messages.filter { $0.kind == .callRecord && !$0.text.contains("视频通话") }.count
    }

    var videoCallRecordCount: Int {
        messages.filter { $0.kind == .callRecord && $0.text.contains("视频通话") }.count
    }

    func markLaunchVideoWatched() {
        hasWatchedLaunchVideo = true
        storage.saveHasWatchedLaunchVideo(true)
    }

    func completeLocalLogin(phoneNumber: String) {
        completeVerifiedLogin(phoneNumber: phoneNumber)
    }

    func completeVerifiedLogin(phoneNumber: String, loggedInAt: Date = Date()) {
        let session = AuthSession(phoneNumber: phoneNumber, loggedInAt: loggedInAt)
        authSession = session
        storage.saveAuthSession(session)
        syncBackendSnapshot()
    }

    func acceptAIDataSharing() {
        hasAcceptedAIDataSharing = true
        storage.saveHasAcceptedAIDataSharing(
            true,
            version: Self.currentAIDataSharingConsentVersion,
            acceptedAt: Date()
        )
        shouldPresentAIDataSharingConsent = false
        warmUpVoiceConnection()
    }

    func revokeAIDataSharingConsent() {
        hasAcceptedAIDataSharing = false
        shouldPresentAIDataSharingConsent = false
        voiceWarmupTask?.cancel()
        voiceWarmupTask = nil
        stopVoicePlayback()
        storage.saveHasAcceptedAIDataSharing(false)
    }

    func requestAIDataSharingConsent() {
        shouldPresentAIDataSharingConsent = true
    }

    @discardableResult
    func requireAIDataSharingConsent() -> Bool {
        guard hasAcceptedAIDataSharing else {
            requestAIDataSharingConsent()
            errorMessage = "请先阅读并同意 AI 与语音服务数据共享说明。不同意时，App 不会把聊天内容发送给第三方 AI 服务。"
            return false
        }
        return true
    }

    func signOut() {
        authSession = nil
        storage.clearAuthSession()
        ZhiXiaProactiveNotification.clearPersistedState()
        proactiveScheduler.removeAllPendingProactiveNotifications()
    }

    func completeOnboarding(
        nickname: String,
        avatarID: String,
        customAvatarData: Data? = nil,
        personaID: CompanionPersonaID
    ) {
        let trimmedName = UserNicknameValidator.normalized(nickname)
        guard UserNicknameValidator.isValid(trimmedName) else { return }

        let persona = personaID.persona
        profile = UserProfile(
            nickname: trimmedName,
            avatarID: avatarID,
            customAvatarData: customAvatarData,
            personaID: personaID
        )
        storage.saveProfile(profile)
        relationshipMemory.rememberOnboardingName(trimmedName, persona: persona)
        relationshipMemory.rememberIntroAlbum(persona: persona)
        storage.saveRelationshipMemory(relationshipMemory)
        recordRelationshipProgress(.onboarding)

        if messages.isEmpty {
            messages.append(
                ChatMessage(
                    speaker: .companion,
                    text: String(format: persona.firstMessageTemplate, trimmedName)
                )
            )
            storage.saveMessages(messages)
        }

        activateProactiveMessaging()
        syncBackendSnapshot()
    }

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard requireAIDataSharingConsent() else {
            return
        }

        let userMessage = ChatMessage(speaker: .user, text: text)
        messages.append(userMessage)
        storage.saveMessages(messages)
        recordBackendUsage(eventType: .textMessage, amount: 1)
        relationshipMemory.rememberFromUserText(text, persona: currentPersona)
        storage.saveRelationshipMemory(relationshipMemory)
        recordRelationshipProgress(.userMessage)
        if Self.isMeaningfulRelationshipShare(text) {
            recordRelationshipProgress(.meaningfulShare)
        }
        activateProactiveMessaging()
        errorMessage = nil

        Task {
            await reply(to: text)
        }
    }

    func respondToCallUtterance(
        _ rawText: String,
        callHistory: [ChatMessage],
        speakerOn: Bool,
        onPlaybackFinished: (() -> Void)? = nil
    ) async throws -> CallSpeechResult {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw URLError(.cannotDecodeContentData)
        }
        guard requireAIDataSharingConsent() else {
            throw URLError(.userAuthenticationRequired)
        }

        errorMessage = nil
        relationshipMemory.rememberFromUserText(text, persona: currentPersona)
        storage.saveRelationshipMemory(relationshipMemory)
        if Self.isMeaningfulRelationshipShare(text) {
            recordRelationshipProgress(.meaningfulShare)
        }
        let textHistory = messages.filter { $0.kind == .text }
        let currentCallTurn = ChatMessage(speaker: .user, text: text)

        let reply = try await chatService.expressiveReply(
            to: text,
            profile: profile,
            history: textHistory + callHistory + [currentCallTurn],
            relationshipMemory: relationshipMemory,
            relationshipProgress: relationshipProgress,
            settings: settings
        )
        let replyText = reply.displayText
        let persona = currentPersona
        let voiceProfile = VoiceEmotionProfile.classify(
            text: replyText,
            relationshipStage: relationshipProgress.stage,
            persona: persona
        )

        let audioData = try await voicePlaybackService.synthesizeSpeech(
            text: replyText,
            settings: settings,
            voiceID: persona.ttsVoiceID,
            voiceProfile: voiceProfile
        )
        let duration = try voicePlaybackService.play(
            audioData,
            speakerOn: speakerOn,
            onFinished: onPlaybackFinished
        )

        return CallSpeechResult(
            userText: text,
            replyText: replyText,
            expression: reply.expression,
            audioDuration: duration
        )
    }

    func respondToVideoCallUtterance(
        _ rawText: String,
        callHistory: [ChatMessage],
        speakerOn: Bool,
        onPlaybackFinished: (() -> Void)? = nil
    ) async throws -> CallSpeechResult {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw URLError(.cannotDecodeContentData)
        }
        guard requireAIDataSharingConsent() else {
            throw URLError(.userAuthenticationRequired)
        }
        guard currentPersona.id == .zhixia else {
            throw URLError(.unsupportedURL)
        }

        errorMessage = nil
        relationshipMemory.rememberFromUserText(text, persona: currentPersona)
        storage.saveRelationshipMemory(relationshipMemory)
        recordRelationshipProgress(.userMessage)
        if Self.isMeaningfulRelationshipShare(text) {
            recordRelationshipProgress(.meaningfulShare)
        }

        let textHistory = messages.filter { $0.kind == .text }
        let currentVideoTurn = ChatMessage(speaker: .user, text: text)
        let transientVideoHistory = callHistory.filter { $0.kind == .text }
        let reply: AssistantReply
        do {
            reply = try await chatService.expressiveReply(
                to: text,
                profile: profile,
                history: textHistory + transientVideoHistory + [currentVideoTurn],
                relationshipMemory: relationshipMemory,
                relationshipProgress: relationshipProgress,
                settings: settings,
                contextInstruction: Self.zhixiaVideoCallContextInstruction
            )
        } catch {
            #if DEBUG
            print("ZhiXiaVideoCall chat reply failed: \(error)")
            #endif

            let fallbackText = "我刚刚卡了一下，但我听见你了。你再说一次，好不好？"
            let duration = await playVideoCallSpeech(
                fallbackText,
                speakerOn: speakerOn,
                onPlaybackFinished: onPlaybackFinished
            )
            return CallSpeechResult(
                userText: text,
                replyText: fallbackText,
                expression: .worried,
                audioDuration: duration
            )
        }

        let replyText = reply.displayText
        let duration = await playVideoCallSpeech(
            replyText,
            speakerOn: speakerOn,
            onPlaybackFinished: onPlaybackFinished
        )
        return CallSpeechResult(
            userText: text,
            replyText: replyText,
            expression: reply.expression,
            audioDuration: duration
        )
    }

    func speakCallInterjection(
        _ rawText: String,
        expression: CompanionExpression,
        speakerOn: Bool,
        onPlaybackFinished: (() -> Void)? = nil
    ) async throws -> CallSpeechResult {
        guard requireAIDataSharingConsent() else {
            throw URLError(.userAuthenticationRequired)
        }

        let text = SpeechTextSanitizer.removeStageDirections(from: rawText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let replyText = text.isEmpty ? "你刚刚是不是咳嗽了？先别急着说话，喝口水，好不好？我在这儿等你。" : text
        let voiceProfile = VoiceEmotionProfile.classify(
            text: replyText,
            relationshipStage: relationshipProgress.stage,
            persona: currentPersona
        )
        let audioData = try await voicePlaybackService.synthesizeSpeech(
            text: replyText,
            settings: settings,
            voiceID: currentPersona.ttsVoiceID,
            voiceProfile: voiceProfile
        )
        let duration = try voicePlaybackService.play(
            audioData,
            speakerOn: speakerOn,
            onFinished: onPlaybackFinished
        )

        return CallSpeechResult(
            userText: "",
            replyText: replyText,
            expression: expression,
            audioDuration: duration
        )
    }

    func recordCall(startedAt: Date, endedAt: Date = Date()) {
        let seconds = max(0, Int(endedAt.timeIntervalSince(startedAt).rounded()))
        guard seconds >= 1 else { return }

        messages.append(
            ChatMessage(
                speaker: .companion,
                text: "通话 \(Self.callDurationText(seconds: seconds))",
                kind: .callRecord
            )
        )
        storage.saveMessages(messages)
        recordRelationshipProgress(.callCompleted(seconds: seconds))
        recordBackendUsage(eventType: .voiceCall, amount: 1, durationSeconds: seconds)
        activateProactiveMessaging()
    }

    func recordVideoCall(startedAt: Date, endedAt: Date = Date()) {
        let seconds = max(0, Int(endedAt.timeIntervalSince(startedAt).rounded()))
        guard seconds >= 1 else { return }

        messages.append(
            ChatMessage(
                speaker: .companion,
                text: "视频通话 \(Self.callDurationText(seconds: seconds))",
                kind: .callRecord
            )
        )
        storage.saveMessages(messages)
        recordRelationshipProgress(.callCompleted(seconds: seconds))
        recordBackendUsage(eventType: .videoCall, amount: 1, durationSeconds: seconds)
        activateProactiveMessaging()
    }

    func syncBackendSnapshot(activeProductID: String? = nil, membershipLabel: String? = nil) {
        if membershipLabel != nil {
            syncedMembershipProductID = activeProductID
            syncedMembershipLabel = membershipLabel
        }
        let payload = backendUserSnapshot(
            activeProductID: activeProductID,
            membershipLabel: membershipLabel
        )
        Task { [backendTelemetryService] in
            await backendTelemetryService.syncUser(payload)
        }
    }

    func recordMembershipPurchase(_ purchase: MembershipPurchaseTelemetry, membershipLabel: String) {
        syncedMembershipProductID = purchase.productID
        syncedMembershipLabel = membershipLabel
        let payload: [String: Any] = backendUserSnapshot(
            activeProductID: purchase.productID,
            membershipLabel: membershipLabel
        ).merging([
            "productID": purchase.productID,
            "transactionID": purchase.transactionID,
            "originalTransactionID": purchase.originalTransactionID,
            "displayPrice": purchase.displayPrice,
            "purchasedAt": BackendTelemetryService.isoString(from: purchase.purchasedAt),
            "expiresAt": purchase.expiresAt.map { BackendTelemetryService.isoString(from: $0) } ?? ""
        ]) { _, new in new }

        Task { [backendTelemetryService] in
            await backendTelemetryService.recordPurchase(payload)
        }
    }

    private func recordBackendUsage(
        eventType: BackendUsageEventType,
        amount: Int,
        durationSeconds: Int = 0
    ) {
        let payload: [String: Any] = backendUserSnapshot().merging([
            "eventType": eventType.rawValue,
            "amount": max(1, amount),
            "durationSeconds": max(0, durationSeconds)
        ]) { _, new in new }

        Task { [backendTelemetryService] in
            await backendTelemetryService.recordUsage(payload)
        }
    }

    private func backendUserSnapshot(
        activeProductID: String? = nil,
        membershipLabel: String? = nil
    ) -> [String: Any] {
        let resolvedProductID = activeProductID ?? syncedMembershipProductID ?? ""
        let resolvedMembershipLabel = membershipLabel ?? syncedMembershipLabel ?? ""
        let payload: [String: Any] = [
            "localUserID": installID,
            "phoneNumber": authSession?.phoneNumber ?? "",
            "nickname": profile.nickname,
            "personaID": profile.personaID?.rawValue ?? "",
            "profileConfigured": profile.isConfigured,
            "relationshipStage": relationshipProgress.stage.rawValue,
            "membershipProductID": resolvedProductID,
            "membershipLabel": resolvedMembershipLabel,
            "textMessageCount": userTextMessageCount,
            "companionReplyCount": companionTextMessageCount,
            "voiceCallCount": voiceCallRecordCount,
            "videoCallCount": videoCallRecordCount
        ]
        return payload
    }

    func activateProactiveMessaging() {
        guard canUseProactiveMessaging else { return }

        proactiveScheduleTask?.cancel()
        let currentProfile = profile
        let currentMemory = relationshipMemory
        let currentRelationshipProgress = relationshipProgress
        let currentMessages = messages
        proactiveScheduleTask = Task { [proactiveScheduler] in
            await proactiveScheduler.refreshSchedule(
                profile: currentProfile,
                relationshipMemory: currentMemory,
                relationshipProgress: currentRelationshipProgress,
                messages: currentMessages
            )
        }
    }

    @discardableResult
    func syncDueProactiveMessages(now: Date = Date()) -> Bool {
        guard canUseProactiveMessaging else { return false }
        let dueMessages = ZhiXiaProactiveNotification.dueScheduledMessages(now: now)
        return acceptProactiveMessages(dueMessages)
    }

    @discardableResult
    func acceptProactiveNotification(userInfo: [AnyHashable: Any]) -> Bool {
        guard canUseProactiveMessaging,
              let tappedMessage = ZhiXiaProactiveNotification.scheduledMessage(from: userInfo) else {
            return false
        }

        let dueBatchMessages = ZhiXiaProactiveNotification.dueScheduledMessages(batchID: tappedMessage.batchID)
        let messagesToAccept = dueBatchMessages.isEmpty ? [tappedMessage] : dueBatchMessages
        return acceptProactiveMessages(messagesToAccept)
    }

    private func acceptProactiveMessages(_ proactiveMessages: [ZhiXiaProactiveScheduledMessage]) -> Bool {
        let sortedMessages = proactiveMessages.sorted { lhs, rhs in
            if lhs.scheduledAt == rhs.scheduledAt {
                return lhs.index < rhs.index
            }
            return lhs.scheduledAt < rhs.scheduledAt
        }
        guard !sortedMessages.isEmpty else { return false }

        let idsToClear = Set(sortedMessages.map(\.id))
        let newMessages = sortedMessages.filter { !storage.hasHandledProactiveNotification(id: $0.id) }
        ZhiXiaProactiveNotification.removeScheduledMessages(ids: idsToClear)

        guard !newMessages.isEmpty else { return true }

        messages.append(contentsOf: newMessages.map { proactiveMessage in
            ChatMessage(
                speaker: .companion,
                text: proactiveMessage.text.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: proactiveMessage.scheduledAt,
                kind: proactiveMessage.chatKind
            )
        })
        for proactiveMessage in newMessages {
            storage.markHandledProactiveNotification(id: proactiveMessage.id)
        }
        storage.saveMessages(messages)
        recordRelationshipProgress(.proactiveOpened)
        errorMessage = nil

        #if os(iOS)
        UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: idsToClear.map { "\(ZhiXiaProactiveNotification.identifierPrefix)\($0)" }
        )
        #endif

        activateProactiveMessaging()
        return true
    }

    func toggleTranscript(for messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].isTranscriptVisible.toggle()
        storage.saveMessages(messages)
    }

    func playVoice(for messageID: UUID) {
        guard let message = messages.first(where: { $0.id == messageID }),
              message.speaker == .companion,
              message.hasVoice else {
            return
        }

        if activeVoiceMessageID == messageID {
            stopVoicePlayback()
            return
        }

        loadingVoiceMessageID = messageID
        errorMessage = nil
        voiceTipMessage = nil

        Task {
            await playVoiceMessage(message)
        }
    }

    func stopVoicePlayback() {
        voicePlaybackService.stop()
        voiceResetTask?.cancel()
        voiceResetTask = nil
        activeVoiceMessageID = nil
        loadingVoiceMessageID = nil
        voiceTipMessage = nil
    }

    func warmUpVoiceConnection() {
        guard hasAcceptedAIDataSharing else { return }
        guard voiceWarmupTask == nil else { return }

        let currentSettings = settings
        voiceWarmupTask = Task { [weak self] in
            do {
                try await self?.voicePlaybackService.warmUp(settings: currentSettings)
                print("MiniMax voice warmup succeeded.")
            } catch {
                print("MiniMax voice warmup skipped: \(error)")
            }

            await MainActor.run {
                self?.voiceWarmupTask = nil
            }
        }
    }

    func resetForTesting() {
        profile = .empty
        messages = []
        relationshipMemory = .empty
        relationshipProgress = .empty
        stageCelebration = nil
        stopVoicePlayback()
        voiceWarmupTask?.cancel()
        voiceWarmupTask = nil
        proactiveScheduleTask?.cancel()
        proactiveScheduleTask = nil
        voiceAudioCache.removeAll()
        storage.clear()
    }

    func deleteAccountAndLocalData() {
        let payload = backendUserSnapshot()
        proactiveScheduleTask?.cancel()
        proactiveScheduleTask = nil
        stopVoicePlayback()
        voiceWarmupTask?.cancel()
        voiceWarmupTask = nil
        voiceAudioCache.removeAll()

        profile = .empty
        messages = []
        relationshipMemory = .empty
        relationshipProgress = .empty
        authSession = nil
        hasWatchedLaunchVideo = false
        stageCelebration = nil
        errorMessage = nil
        voiceTipMessage = nil
        syncedMembershipProductID = nil
        syncedMembershipLabel = nil
        storage.clear()
        ZhiXiaProactiveNotification.clearPersistedState()
        proactiveScheduler.removeAllPendingProactiveNotifications()

        Task { [backendTelemetryService] in
            await backendTelemetryService.deleteUserData(payload)
        }
    }

    private func reply(to userText: String) async {
        isReplying = true
        defer { isReplying = false }

        do {
            let reply = try await chatService.expressiveReply(
                to: userText,
                profile: profile,
                history: messages.filter { $0.kind == .text },
                relationshipMemory: relationshipMemory,
                relationshipProgress: relationshipProgress,
                settings: settings
            )
            let replyText = reply.displayText
            let replyBubbles = reply.messageTexts.isEmpty ? [replyText] : reply.messageTexts
            let voiceBubbleIndex = Self.voiceBubbleIndex(in: replyBubbles)
            let voiceEligible = replyText.count > 4 && Int.random(in: 0..<100) < 80
            for (index, bubbleText) in replyBubbles.enumerated() {
                let hasVoice = voiceEligible && index == voiceBubbleIndex
                messages.append(
                    ChatMessage(
                        speaker: .companion,
                        text: bubbleText,
                        hasVoice: hasVoice,
                        voiceDuration: hasVoice ? Self.estimatedVoiceDuration(for: bubbleText) : 0
                    )
                )
            }
            if let stickerID = ZhiXiaStickerPicker.pick(
                userText: userText,
                replyText: replyText,
                relationshipStage: relationshipProgress.stage,
                recentMessages: messages
            ) {
                messages.append(
                    ChatMessage(
                        speaker: .companion,
                        text: stickerID.rawValue,
                        kind: .sticker
                    )
                )
            }
            storage.saveMessages(messages)
            recordBackendUsage(eventType: .companionReply, amount: replyBubbles.count)
            activateProactiveMessaging()
        } catch {
            errorMessage = currentPersona.networkErrorText
            messages.append(
                ChatMessage(
                    speaker: .companion,
                    text: currentPersona.fallbackReplyText
                )
            )
            storage.saveMessages(messages)
            recordBackendUsage(eventType: .companionReply, amount: 1)
            activateProactiveMessaging()
        }
    }

    private func playVideoCallSpeech(
        _ text: String,
        speakerOn: Bool,
        onPlaybackFinished: (() -> Void)? = nil
    ) async -> TimeInterval {
        guard requireAIDataSharingConsent() else {
            return TimeInterval(Self.estimatedVoiceDuration(for: text))
        }

        let voiceProfile = VoiceEmotionProfile.classify(
            text: text,
            relationshipStage: relationshipProgress.stage,
            persona: currentPersona
        )

        do {
            let audioData = try await voicePlaybackService.synthesizeSpeech(
                text: text,
                settings: settings,
                voiceID: currentPersona.ttsVoiceID,
                voiceProfile: voiceProfile
            )
            voiceTipMessage = nil
            return try voicePlaybackService.play(
                audioData,
                speakerOn: speakerOn,
                onFinished: onPlaybackFinished
            )
        } catch {
            voiceTipMessage = "知夏的语音刚刚没播放出来，但她已经回复你了。"
            #if DEBUG
            print("ZhiXiaVideoCall voice playback failed: \(error)")
            #endif
            return TimeInterval(Self.estimatedVoiceDuration(for: text))
        }
    }

    private static func estimatedVoiceDuration(for text: String) -> Int {
        let cleanText = SpeechTextSanitizer.removeStageDirections(from: text)
        let count = cleanText.filter { !$0.isWhitespace && !$0.isPunctuation }.count
        return max(1, min(60, Int(ceil(Double(count) / 4.2 + 0.9))))
    }

    private static func voiceBubbleIndex(in texts: [String]) -> Int {
        guard !texts.isEmpty else { return 0 }
        if let index = texts.lastIndex(where: { text in
            let count = text.filter { !$0.isWhitespace && !$0.isPunctuation }.count
            return count >= 6
        }) {
            return index
        }
        return texts.count - 1
    }

    private static func callDurationText(seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private static let zhixiaVideoCallContextInstruction = """
    当前不是普通文字聊天，而是用户和知夏正在视频电话里说话。
    - 回复必须像能直接说出口的语音，不要写长段落，不要像文章。
    - 每轮优先 1 到 3 句短句，总字数尽量控制在 45 字以内；情绪很重时可以稍长，但仍然像电话里低声回应。
    - 知夏能看见用户把手机放在桌上，也能感到自己正在镜头前陪对方。可以自然提到“我看着你”“手机放那儿就好”“我在这边听着”，但不要每次都提。
    - 多用自然停顿和轻声靠近的感觉，避免客服腔、心理咨询腔、说明书腔。
    - 如果用户沉默、累、失眠或情绪低落，先稳住他，再轻轻追问一句。
    - 不要输出动作括号或舞台提示，画面表情由 App 控制。
    """

    private func recordRelationshipProgress(_ event: RelationshipProgressEvent) {
        let previousPoints = relationshipProgress.points
        let previousStage = relationshipProgress.stage
        relationshipProgress.record(event)
        guard relationshipProgress.points != previousPoints else { return }
        storage.saveRelationshipProgress(relationshipProgress)

        let newStage = relationshipProgress.stage
        guard newStage != previousStage else { return }
        presentRelationshipStageUpgrade(newStage)
    }

    func dismissStageCelebration(id: UUID) {
        guard stageCelebration?.id == id else { return }
        stageCelebration = nil
    }

    private func presentRelationshipStageUpgrade(_ stage: RelationshipStage) {
        guard profile.isConfigured else { return }
        let persona = currentPersona
        let message = stage.upgradeMessage(nickname: profile.nickname, persona: persona)
        let celebration = RelationshipStageCelebration(
            stage: stage,
            title: stage.title(for: persona),
            message: message
        )
        stageCelebration = celebration

        messages.append(
            ChatMessage(
                speaker: .companion,
                text: message,
                hasVoice: false
            )
        )
        storage.saveMessages(messages)
    }

    private var canUseProactiveMessaging: Bool {
        firstLaunchState.step == .main && !Self.isProactiveMessagingSuppressedForLaunchArguments
    }

    private static var isProactiveMessagingSuppressedForLaunchArguments: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return [
            "-useAppStoreDemoData",
            "-openIntroAlbumForVisualCheck",
            "-openChatForVisualCheck",
            "-openCallForVisualCheck",
            "-openVideoCallForVisualCheck"
        ].contains { arguments.contains($0) }
    }

    private static func isMeaningfulRelationshipShare(_ text: String) -> Bool {
        let normalized = text.normalizedForVoiceMatching
        return normalized.containsAny([
            "我喜欢", "我讨厌", "我害怕", "我怕", "压力", "难过", "崩溃",
            "失眠", "睡不着", "想哭", "孤独", "前任", "女朋友", "男朋友",
            "家里", "朋友", "秘密", "不想说", "没人懂", "不值得", "焦虑"
        ])
    }

    private func playVoiceMessage(_ message: ChatMessage) async {
        guard requireAIDataSharingConsent() else {
            loadingVoiceMessageID = nil
            activeVoiceMessageID = nil
            voiceTipMessage = nil
            return
        }

        do {
            let audioData: Data
            if let cached = voiceAudioCache[message.id] {
                audioData = cached
            } else {
                let voiceProfile = VoiceEmotionProfile.classify(
                    text: message.text,
                    relationshipStage: relationshipProgress.stage,
                    persona: currentPersona
                )
                audioData = try await voicePlaybackService.synthesizeSpeech(
                    text: message.text,
                    settings: settings,
                    voiceID: currentPersona.ttsVoiceID,
                    voiceProfile: voiceProfile
                )
                voiceAudioCache[message.id] = audioData
            }

            guard loadingVoiceMessageID == message.id else { return }
            #if os(iOS)
            voiceTipMessage = ZhiXiaAudioSession.isOutputVolumeLow
                ? "声音有点小，可以按手机音量键调高一点。"
                : nil
            #endif
            let duration = try voicePlaybackService.playChatVoiceMessage(audioData)

            voiceResetTask?.cancel()
            loadingVoiceMessageID = nil
            activeVoiceMessageID = message.id

            voiceResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                await MainActor.run {
                    guard self?.activeVoiceMessageID == message.id else { return }
                    self?.activeVoiceMessageID = nil
                    self?.voiceResetTask = nil
                    self?.voiceTipMessage = nil
                }
            }
        } catch {
            loadingVoiceMessageID = nil
            activeVoiceMessageID = nil
            voiceTipMessage = nil
            errorMessage = "这条语音暂时没播放出来，请确认服务器上的语音服务已启动。"
            print("Voice playback failed: \(error)")
        }
    }
}

@MainActor
final class MembershipStore: ObservableObject {
    static let monthlyProductID = "zhixia.vip.monthly"
    static let yearlyProductID = "zhixia.vip.yearly"
    static let productIDs = [monthlyProductID, yearlyProductID]
    static let freeTextMessageLimit = 50
    static let supportURL = URL(string: "https://example.com/support")!
    static let privacyURL = URL(string: "https://example.com/privacy")!
    static let termsURL = URL(string: "https://example.com/terms")!
#if DEBUG
    static let debugPremiumOverrideKey = "ZhiXiaDebugPremiumOverride"
#endif

    @Published private(set) var products: [Product] = []
    @Published private(set) var activeProductID: String?
    @Published private(set) var latestPurchaseEvent: MembershipPurchaseTelemetry?
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    @Published var statusMessage: String?
    @Published var presentedPaywallReason: MembershipPaywallReason?
#if DEBUG
    @Published private var isDebugPremiumOverrideEnabled = false
#endif

    private var hasStarted = false
    private var transactionUpdatesTask: Task<Void, Never>?

    var isPremium: Bool {
#if DEBUG
        isDebugPremiumOverrideEnabled || activeProductID != nil
#else
        activeProductID != nil
#endif
    }

    var membershipLabel: String {
#if DEBUG
        if isDebugPremiumOverrideEnabled {
            return "测试会员"
        }
#endif
        guard let activeProductID else { return "未开通" }
        switch activeProductID {
        case Self.monthlyProductID:
            return "月度会员"
        case Self.yearlyProductID:
            return "年度会员"
        default:
            return "会员已开通"
        }
    }

    deinit {
        transactionUpdatesTask?.cancel()
    }

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
#if DEBUG
        refreshDebugPremiumOverride()
#endif
        listenForTransactionUpdates()
        await refreshEntitlements()
        await loadProducts()
    }

    func loadProducts() async {
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let loadedProducts = try await Product.products(for: Self.productIDs)
            products = loadedProducts.sorted { productSortIndex($0.id) < productSortIndex($1.id) }
            if products.isEmpty {
                statusMessage = "会员商品还没有在 App Store Connect 中配置完成。"
            } else if statusMessage == "会员商品还没有在 App Store Connect 中配置完成。" {
                statusMessage = nil
            }
        } catch {
            statusMessage = "会员商品暂时没有加载成功，请稍后再试。"
        }
    }

    func product(for productID: String) -> Product? {
        products.first { $0.id == productID }
    }

    func canSendTextMessage(currentUserTextCount: Int) -> Bool {
        isPremium || currentUserTextCount < Self.freeTextMessageLimit
    }

    func remainingFreeTextMessages(currentUserTextCount: Int) -> Int {
        max(0, Self.freeTextMessageLimit - currentUserTextCount)
    }

    func presentPaywall(_ reason: MembershipPaywallReason) {
        presentedPaywallReason = reason
    }

    func purchase(_ product: Product) async {
        guard !isPurchasing else { return }
        isPurchasing = true
        statusMessage = nil
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try verifiedTransaction(verification)
                await transaction.finish()
                await refreshEntitlements()
                latestPurchaseEvent = MembershipPurchaseTelemetry(
                    transactionID: String(transaction.id),
                    originalTransactionID: String(transaction.originalID),
                    productID: transaction.productID,
                    displayPrice: product.displayPrice,
                    purchasedAt: transaction.purchaseDate,
                    expiresAt: transaction.expirationDate
                )
                statusMessage = "会员已开通。"
                presentedPaywallReason = nil
            case .pending:
                statusMessage = "购买正在等待 Apple 处理。"
            case .userCancelled:
                break
            @unknown default:
                statusMessage = "购买状态暂时无法确认，请稍后恢复购买。"
            }
        } catch {
            statusMessage = "购买没有完成，请稍后再试。"
        }
    }

    func restorePurchases() async {
        statusMessage = nil
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            statusMessage = isPremium ? "购买已恢复。" : "没有找到有效会员订阅。"
        } catch {
            statusMessage = "恢复购买失败，请稍后再试。"
        }
    }

    func refreshEntitlements() async {
        var validProductID: String?
        for await result in StoreKit.Transaction.currentEntitlements {
            guard let transaction = try? verifiedTransaction(result),
                  Self.productIDs.contains(transaction.productID),
                  transaction.revocationDate == nil else {
                continue
            }
            validProductID = transaction.productID
        }
        activeProductID = validProductID
#if DEBUG
        refreshDebugPremiumOverride()
#endif
    }

    private func listenForTransactionUpdates() {
        transactionUpdatesTask?.cancel()
        transactionUpdatesTask = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                guard let self else { return }
                await self.handleTransactionUpdate(result)
            }
        }
    }

    private func handleTransactionUpdate(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard let transaction = try? verifiedTransaction(result) else { return }
        await transaction.finish()
        await refreshEntitlements()
    }

    private func verifiedTransaction(_ result: VerificationResult<StoreKit.Transaction>) throws -> StoreKit.Transaction {
        switch result {
        case .verified(let transaction):
            return transaction
        case .unverified(_, let error):
            throw error
        }
    }

    private func productSortIndex(_ productID: String) -> Int {
        Self.productIDs.firstIndex(of: productID) ?? Int.max
    }

#if DEBUG
    private func refreshDebugPremiumOverride() {
        isDebugPremiumOverrideEnabled = UserDefaults.standard.bool(forKey: Self.debugPremiumOverrideKey)
    }
#endif
}

final class VoicePlaybackService: NSObject, AVAudioPlayerDelegate {
    private static let synthesisVolume = 12.0
    private static let outputGainDecibels = 10.0
    private var player: AVAudioPlayer?
    private var chatVoiceRouteController: ChatVoiceRouteController?
    private var playbackFinishedHandler: (() -> Void)?

    func warmUp(settings: AppSettings) async throws {
        if settings.runtimeMode == .mock {
            return
        }

        var request = URLRequest(url: warmupEndpoint(from: settings.ttsEndpoint))
        request.httpMethod = "GET"
        request.timeoutInterval = 20

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }

    func synthesizeSpeech(
        text: String,
        settings: AppSettings,
        voiceID: String,
        voiceProfile: VoiceEmotionProfile = .warm
    ) async throws -> Data {
        let spokenText = SpeechTextSanitizer.removeStageDirections(from: text)
        let requestText = spokenText.isEmpty ? "嗯。" : spokenText
        if settings.runtimeMode == .mock {
            let estimatedDuration = min(3.0, max(0.6, Double(requestText.count) * 0.08))
            return Self.silentWav(duration: estimatedDuration)
        }

        let performanceText = VoicePerformanceText.decorate(
            requestText,
            voiceID: voiceID,
            voiceProfile: voiceProfile
        )
        var request = URLRequest(url: settings.ttsEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            MiniMaxSpeechRequest(
                text: performanceText,
                voice: voiceID,
                emotion: voiceProfile.emotion,
                emotionState: voiceProfile.emotionState,
                emotionIntensity: voiceProfile.emotionIntensity,
                voiceStyle: voiceProfile.voiceStyle,
                stylePrompt: voiceProfile.stylePrompt,
                speed: voiceProfile.speed,
                volume: Self.synthesisVolume,
                motion: voiceProfile.motion,
                face: voiceProfile.face,
                gaze: "look_at_user"
            )
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode),
              !data.isEmpty else {
            throw URLError(.badServerResponse)
        }

        return data
    }

    @MainActor
    func play(
        _ audioData: Data,
        speakerOn: Bool = true,
        onFinished: (() -> Void)? = nil
    ) throws -> TimeInterval {
        stop()
        playbackFinishedHandler = onFinished

        #if os(iOS)
        try ZhiXiaAudioSession.configureForCall(speakerOn: speakerOn)
        #endif

        let player = try AVAudioPlayer(data: Self.applyingOutputGain(to: audioData))
        player.delegate = self
        player.volume = 1.0
        player.prepareToPlay()
        player.play()
        self.player = player

        #if os(iOS)
        try? ZhiXiaAudioSession.configureForCall(speakerOn: speakerOn)
        #endif

        return max(0.2, player.duration)
    }

    @MainActor
    func playChatVoiceMessage(_ audioData: Data) throws -> TimeInterval {
        stop()
        playbackFinishedHandler = nil

        #if os(iOS)
        let routeController = ChatVoiceRouteController()
        try routeController.start()
        chatVoiceRouteController = routeController
        #endif

        let player = try AVAudioPlayer(data: Self.applyingOutputGain(to: audioData))
        player.delegate = self
        player.volume = 1.0
        player.prepareToPlay()
        player.play()
        self.player = player

        #if os(iOS)
        try? routeController.routeForCurrentProximityState()
        #endif

        return max(0.2, player.duration)
    }

    @MainActor
    func stop() {
        player?.stop()
        player = nil
        playbackFinishedHandler = nil
        stopChatVoiceRoute()
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.finishPlaybackIfCurrent(player)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        Task { @MainActor in
            self.finishPlaybackIfCurrent(player)
        }
    }

    @MainActor
    private func finishPlaybackIfCurrent(_ player: AVAudioPlayer) {
        guard self.player === player else { return }
        self.player = nil
        let handler = playbackFinishedHandler
        playbackFinishedHandler = nil
        stopChatVoiceRoute()
        handler?()
    }

    @MainActor
    private func stopChatVoiceRoute() {
        chatVoiceRouteController?.stop()
        chatVoiceRouteController = nil
    }

    private static func applyingOutputGain(to audioData: Data) -> Data {
        guard abs(outputGainDecibels) >= 0.01 else { return audioData }

        var bytes = [UInt8](audioData)
        guard bytes.count >= 44,
              bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
              bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 else {
            return audioData
        }

        var audioFormat: UInt16?
        var bitsPerSample: UInt16?
        var dataRange: Range<Int>?
        var offset = 12

        while offset + 8 <= bytes.count {
            let chunkID = String(bytes: bytes[offset ..< offset + 4], encoding: .ascii) ?? ""
            let chunkSize = Int(littleEndianUInt32(bytes, at: offset + 4))
            let chunkStart = offset + 8
            guard chunkStart <= bytes.count else { break }

            let chunkEnd = min(bytes.count, chunkStart + chunkSize)
            if chunkID == "fmt ", chunkStart + 16 <= chunkEnd {
                audioFormat = littleEndianUInt16(bytes, at: chunkStart)
                bitsPerSample = littleEndianUInt16(bytes, at: chunkStart + 14)
            } else if chunkID == "data" {
                dataRange = chunkStart ..< chunkEnd
            }

            let nextOffset = chunkStart + chunkSize + (chunkSize % 2)
            guard nextOffset > offset else { break }
            offset = nextOffset
        }

        guard audioFormat == 1, bitsPerSample == 16, let dataRange, dataRange.count >= 2 else {
            return audioData
        }

        let gain = pow(10.0, outputGainDecibels / 20.0)
        let sampleEnd = dataRange.upperBound - ((dataRange.upperBound - dataRange.lowerBound) % 2)
        for index in stride(from: dataRange.lowerBound, to: sampleEnd, by: 2) {
            let unsignedSample = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
            let sample = Int(Int16(bitPattern: unsignedSample))
            let boosted = clampInt(Int((Double(sample) * gain).rounded()), min: Int(Int16.min), max: Int(Int16.max))
            let encodedSample = UInt16(bitPattern: Int16(boosted))
            bytes[index] = UInt8(encodedSample & 0x00ff)
            bytes[index + 1] = UInt8((encodedSample >> 8) & 0x00ff)
        }

        return Data(bytes)
    }

    private static func littleEndianUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        guard offset + 1 < bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func littleEndianUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        guard offset + 3 < bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func clampInt(_ value: Int, min minimum: Int, max maximum: Int) -> Int {
        max(minimum, min(maximum, value))
    }

    private static func silentWav(duration: TimeInterval, sampleRate: Int = 16_000) -> Data {
        let channelCount = 1
        let bitsPerSample = 16
        let bytesPerSample = bitsPerSample / 8
        let sampleCount = max(1, Int(duration * Double(sampleRate)))
        let dataSize = sampleCount * channelCount * bytesPerSample
        let byteRate = sampleRate * channelCount * bytesPerSample
        let blockAlign = channelCount * bytesPerSample

        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        data.appendLittleEndianUInt32(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.appendLittleEndianUInt32(16)
        data.appendLittleEndianUInt16(1)
        data.appendLittleEndianUInt16(UInt16(channelCount))
        data.appendLittleEndianUInt32(UInt32(sampleRate))
        data.appendLittleEndianUInt32(UInt32(byteRate))
        data.appendLittleEndianUInt16(UInt16(blockAlign))
        data.appendLittleEndianUInt16(UInt16(bitsPerSample))
        data.append(contentsOf: Array("data".utf8))
        data.appendLittleEndianUInt32(UInt32(dataSize))
        data.append(Data(repeating: 0, count: dataSize))
        return data
    }

    private func warmupEndpoint(from ttsEndpoint: URL) -> URL {
        var components = URLComponents(url: ttsEndpoint, resolvingAgainstBaseURL: false)
        components?.path = "/warmup"
        components?.query = nil
        return components?.url ?? ttsEndpoint
    }
}

private final class ChatVoiceRouteController: NSObject {
    private var isMonitoringProximity = false

    @MainActor
    func start() throws {
        #if os(iOS)
        try ZhiXiaAudioSession.configureForChatVoice(output: .speaker)
        UIDevice.current.isProximityMonitoringEnabled = true
        isMonitoringProximity = UIDevice.current.isProximityMonitoringEnabled

        if isMonitoringProximity {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleProximityChanged),
                name: UIDevice.proximityStateDidChangeNotification,
                object: UIDevice.current
            )
            try routeForCurrentProximityState()
        }
        #endif
    }

    @MainActor
    func stop() {
        #if os(iOS)
        if isMonitoringProximity {
            NotificationCenter.default.removeObserver(
                self,
                name: UIDevice.proximityStateDidChangeNotification,
                object: UIDevice.current
            )
        }

        UIDevice.current.isProximityMonitoringEnabled = false
        isMonitoringProximity = false
        try? ZhiXiaAudioSession.deactivate()
        #endif
    }

    @objc private func handleProximityChanged() {
        Task { @MainActor in
            try? self.routeForCurrentProximityState()
        }
    }

    @MainActor
    func routeForCurrentProximityState() throws {
        #if os(iOS)
        let output: ChatVoiceOutput = isMonitoringProximity && UIDevice.current.proximityState ? .receiver : .speaker
        try ZhiXiaAudioSession.configureForChatVoice(output: output)
        #endif
    }
}

private extension Data {
    mutating func appendLittleEndianUInt16(_ value: UInt16) {
        append(UInt8(value & 0x00ff))
        append(UInt8((value >> 8) & 0x00ff))
    }

    mutating func appendLittleEndianUInt32(_ value: UInt32) {
        append(UInt8(value & 0x000000ff))
        append(UInt8((value >> 8) & 0x000000ff))
        append(UInt8((value >> 16) & 0x000000ff))
        append(UInt8((value >> 24) & 0x000000ff))
    }
}

enum ChatVoiceOutput {
    case speaker
    case receiver
}

enum ZhiXiaAudioSession {
    static func configureForCall(speakerOn: Bool) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [
            .allowBluetoothHFP,
            .duckOthers
        ]

        if speakerOn {
            options.insert(.defaultToSpeaker)
        }

        try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
        try session.setActive(true)
        try session.overrideOutputAudioPort(speakerOn ? .speaker : .none)
        #endif
    }

    static func configureForChatVoice(output: ChatVoiceOutput) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()

        switch output {
        case .speaker:
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
            debugLogAudioRoute(reason: "chat voice speaker")
        case .receiver:
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .duckOthers])
            try session.setActive(true)
            try session.overrideOutputAudioPort(.none)
            debugLogAudioRoute(reason: "chat voice receiver")
        }
        #endif
    }

    private static func debugLogAudioRoute(reason: String) {
        #if DEBUG && os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            .map { "\($0.portType.rawValue):\($0.portName)" }
            .joined(separator: ", ")
        print("ZhiXiaAudioRoute[\(reason)] outputs=\(outputs)")
        #endif
    }

    static var isOutputVolumeLow: Bool {
        #if os(iOS)
        AVAudioSession.sharedInstance().outputVolume < 0.18
        #else
        false
        #endif
    }

    static func deactivate() throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }
}

private struct MiniMaxSpeechRequest: Encodable {
    let text: String
    let voice: String
    let emotion: String
    let emotionState: String
    let emotionIntensity: Double
    let voiceStyle: String
    let stylePrompt: String
    let speed: Double
    let volume: Double
    let motion: String
    let face: String
    let gaze: String
}

private enum VoicePerformanceText {
    private static let tonePrefixChancePercent = 35

    static func decorate(
        _ text: String,
        voiceID: String,
        voiceProfile: VoiceEmotionProfile
    ) -> String {
        guard voiceID.contains("Pure-hearted_Boy") else { return text }

        let normalized = text.normalizedForVoiceMatching
        if normalized.containsAny(["哈哈", "笑", "逗你", "离谱"]) {
            return shouldUseTonePrefix() ? "(chuckle) \(text)" : text
        }

        let needsSoftBreath = voiceProfile.voiceStyle == "soft_slow"
            || voiceProfile.voiceStyle == "soft_breath"
            || voiceProfile.voiceStyle == "tearful_soft"
            || normalized.containsAny(["别硬撑", "慢慢说", "我在", "睡不着", "失眠", "累", "想哭"])

        guard needsSoftBreath else { return text }

        let pacedText = withZhiDongNearPauses(text)
        return shouldUseTonePrefix() ? "(breath) \(pacedText)" : pacedText
    }

    private static func shouldUseTonePrefix() -> Bool {
        Int.random(in: 0..<100) < tonePrefixChancePercent
    }

    private static func withZhiDongNearPauses(_ text: String) -> String {
        let pauses = ["<#0.20#>", "<#0.14#>", "<#0.10#>"]
        let punctuation = Set("。！？!?，,")
        var result = ""
        var pauseIndex = 0

        for character in text {
            result.append(character)
            if pauseIndex < pauses.count, punctuation.contains(character) {
                result.append(pauses[pauseIndex])
                pauseIndex += 1
            }
        }

        if pauseIndex == 0 {
            return "\(text)\(pauses[0])"
        }

        return result
    }
}

struct VoiceEmotionProfile {
    let emotion: String
    let emotionState: String
    let emotionIntensity: Double
    let voiceStyle: String
    let stylePrompt: String
    let speed: Double
    let motion: String
    let face: String

    static let warm = VoiceEmotionProfile(
        emotion: "warm",
        emotionState: "Happy",
        emotionIntensity: 0.58,
        voiceStyle: "natural_soft",
        stylePrompt: "自然柔和，像真人聊天，保留呼吸感和细微停顿，不要机械朗读。",
        speed: 1.0,
        motion: "smile_breathe",
        face: "sweet_soft"
    )

    static func classify(
        text: String,
        relationshipStage: RelationshipStage,
        persona: CompanionPersona = .zhixia
    ) -> VoiceEmotionProfile {
        classify(text: text).adjusted(for: relationshipStage, persona: persona)
    }

    static func classify(text: String) -> VoiceEmotionProfile {
        let normalized = text.normalizedForVoiceMatching

        if normalized.containsAny(["眼泪", "想哭", "哭了", "哭泣", "哽咽", "心疼", "舍不得", "失去你", "分别", "不要丢下", "怕你离开", "别离开", "咳嗽", "嗓子", "不舒服", "喝口水"]) {
            return VoiceEmotionProfile(
                emotion: "concerned",
                emotionState: "Sad",
                emotionIntensity: 0.82,
                voiceStyle: "tearful_soft",
                stylePrompt: "轻微哭腔，声音放软放慢，像努力忍住眼泪但仍认真陪着对方。",
                speed: 0.92,
                motion: "lean_in_soft",
                face: "worried_soft"
            )
        }

        if normalized.containsAny(["难过", "孤独", "累了", "害怕", "焦虑", "失眠", "陪你", "抱抱", "别怕", "慢慢来"]) || text.count > 120 {
            return VoiceEmotionProfile(
                emotion: "comforting",
                emotionState: "Spoiled",
                emotionIntensity: 0.76,
                voiceStyle: "soft_slow",
                stylePrompt: "语气轻柔、稍慢，像贴近安慰，停顿自然，不要播音腔。",
                speed: 0.93,
                motion: "lean_in_soft",
                face: "worried_soft"
            )
        }

        if normalized.containsAny(["害羞", "脸红", "宝宝", "亲亲", "想你", "喜欢你", "抱我", "可爱"]) {
            return VoiceEmotionProfile(
                emotion: "shy",
                emotionState: "Shy",
                emotionIntensity: 0.78,
                voiceStyle: "soft_breath",
                stylePrompt: "轻声、带一点害羞气息，句尾柔和，像在近距离说悄悄话。",
                speed: 0.96,
                motion: "shy_glance",
                face: "blush_soft"
            )
        }

        if normalized.containsAny(["哼", "委屈", "我有点生气", "不理你", "才不是", "你坏"]) {
            return VoiceEmotionProfile(
                emotion: "upset",
                emotionState: "Angry",
                emotionIntensity: 0.58,
                voiceStyle: "low_short",
                stylePrompt: "声音放低，短句，带轻微委屈或不满，语气真实但不要凶。",
                speed: 0.98,
                motion: "look_away_short",
                face: "pout"
            )
        }

        if normalized.containsAny(["哈哈", "嘿嘿", "开心", "太好了", "笑", "好呀", "漂亮"]) {
            return VoiceEmotionProfile(
                emotion: "happy",
                emotionState: "Happy",
                emotionIntensity: 0.76,
                voiceStyle: "natural_bright",
                stylePrompt: "自然明亮，带微笑感，节奏轻快但不夸张。",
                speed: 1.03,
                motion: "smile_breathe",
                face: "smile"
            )
        }

        if normalized.containsAny(["乖", "等你", "靠近", "我在", "记得你", "叫你"]) {
            return VoiceEmotionProfile(
                emotion: "spoiled",
                emotionState: "Spoiled",
                emotionIntensity: 0.68,
                voiceStyle: "sweet_close",
                stylePrompt: "亲密、甜一点，距离感近，但不要幼稚或过度撒娇。",
                speed: 0.98,
                motion: "small_sway",
                face: "sweet_soft"
            )
        }

        return .warm
    }

    private func adjusted(for stage: RelationshipStage, persona: CompanionPersona) -> VoiceEmotionProfile {
        let personaProfile = adjusted(for: persona)
        guard stage.voiceWarmthBoost > 0 else { return personaProfile }

        let shouldUseCloserDefault = personaProfile.emotion == "warm" && stage.voiceWarmthBoost >= 0.08
        let stagePrompt = stage.voiceClosenessPrompt(for: persona)
        let speedAdjustment = min(stage.voiceWarmthBoost * 0.35, 0.06)
        let closerVoiceStyle = persona.id == .zhidong ? "soft_breath" : "sweet_close"
        let closerStylePrompt = persona.id == .zhidong
            ? VoiceEmotionProfile.zhiDongNearSoftPrompt
            : personaProfile.stylePrompt

        return VoiceEmotionProfile(
            emotion: shouldUseCloserDefault ? "spoiled" : personaProfile.emotion,
            emotionState: shouldUseCloserDefault ? "Spoiled" : personaProfile.emotionState,
            emotionIntensity: min(1.0, personaProfile.emotionIntensity + stage.voiceWarmthBoost),
            voiceStyle: shouldUseCloserDefault ? closerVoiceStyle : personaProfile.voiceStyle,
            stylePrompt: "\(shouldUseCloserDefault ? closerStylePrompt : personaProfile.stylePrompt)\(stagePrompt)",
            speed: max(persona.id == .zhidong ? 0.94 : 0.9, personaProfile.speed - speedAdjustment),
            motion: shouldUseCloserDefault ? "small_sway" : personaProfile.motion,
            face: shouldUseCloserDefault ? "sweet_soft" : personaProfile.face
        )
    }

    private func adjusted(for persona: CompanionPersona) -> VoiceEmotionProfile {
        guard persona.id == .zhidong else { return self }

        let keepsOriginalMood = ["happy", "laughing", "upset"].contains(emotion.lowercased())
        let adjustedEmotion = keepsOriginalMood ? emotion : "comforting"
        let adjustedEmotionState = keepsOriginalMood ? emotionState : "Spoiled"
        let adjustedIntensity = keepsOriginalMood ? max(0.62, emotionIntensity) : max(0.82, emotionIntensity)

        return VoiceEmotionProfile(
            emotion: adjustedEmotion,
            emotionState: adjustedEmotionState,
            emotionIntensity: min(1.0, adjustedIntensity),
            voiceStyle: "soft_breath",
            stylePrompt: Self.zhiDongNearSoftPrompt,
            speed: 0.94,
            motion: motion,
            face: face
        )
    }

    private static let zhiDongNearSoftPrompt = "近距离、低声、少年感，保留呼吸感，但节奏要自然，不要拖慢，不撒娇。"
}

private extension String {
    var normalizedForVoiceMatching: String {
        lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func containsAny(_ keywords: [String]) -> Bool {
        keywords.contains { localizedCaseInsensitiveContains($0) }
    }
}

struct LocalStorage {
    private let defaults: UserDefaults
    private let profileKey = "zhixia.profile"
    private let messagesKey = "zhixia.messages"
    private let relationshipMemoryKey = "zhixia.relationshipMemory"
    private let relationshipProgressKey = "zhixia.relationshipProgress"
    private let settingsKey = "zhixia.settings"
    private let authSessionKey = "zhixia.authSession"
    private let hasWatchedLaunchVideoKey = "zhixia.hasWatchedLaunchVideo"
    private let hasAcceptedAIDataSharingKey = "zhixia.hasAcceptedAIDataSharing"
    private let aiDataSharingConsentVersionKey = "zhixia.aiDataSharingConsentVersion"
    private let aiDataSharingConsentAcceptedAtKey = "zhixia.aiDataSharingConsentAcceptedAt"
    private let handledProactiveNotificationIDsKey = "zhixia.handledProactiveNotificationIDs"
    private let installIDKey = "zhixia.installID"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadProfile() -> UserProfile {
        load(UserProfile.self, forKey: profileKey) ?? .empty
    }

    func saveProfile(_ profile: UserProfile) {
        save(profile, forKey: profileKey)
    }

    func loadMessages() -> [ChatMessage] {
        load([ChatMessage].self, forKey: messagesKey) ?? []
    }

    func saveMessages(_ messages: [ChatMessage]) {
        save(messages, forKey: messagesKey)
    }

    func loadRelationshipMemory() -> RelationshipMemory {
        load(RelationshipMemory.self, forKey: relationshipMemoryKey) ?? .empty
    }

    func saveRelationshipMemory(_ memory: RelationshipMemory) {
        save(memory, forKey: relationshipMemoryKey)
    }

    func loadRelationshipProgress() -> RelationshipProgress {
        load(RelationshipProgress.self, forKey: relationshipProgressKey) ?? .empty
    }

    func saveRelationshipProgress(_ progress: RelationshipProgress) {
        save(progress, forKey: relationshipProgressKey)
    }

    func loadSettings() -> AppSettings {
        guard let savedSettings = load(AppSettings.self, forKey: settingsKey) else {
            return .local
        }

        if savedSettings.usesLegacyLocalDevelopmentServer || savedSettings.usesRedirectingProductionTtsEndpoint {
            save(AppSettings.local, forKey: settingsKey)
            return .local
        }

        return savedSettings
    }

    func loadAuthSession() -> AuthSession? {
        load(AuthSession.self, forKey: authSessionKey)
    }

    func saveAuthSession(_ session: AuthSession) {
        save(session, forKey: authSessionKey)
    }

    func clearAuthSession() {
        defaults.removeObject(forKey: authSessionKey)
    }

    func loadHasWatchedLaunchVideo() -> Bool {
        defaults.bool(forKey: hasWatchedLaunchVideoKey)
    }

    func saveHasWatchedLaunchVideo(_ hasWatched: Bool) {
        defaults.set(hasWatched, forKey: hasWatchedLaunchVideoKey)
    }

    func loadHasAcceptedAIDataSharing(requiredVersion: Int) -> Bool {
        defaults.bool(forKey: hasAcceptedAIDataSharingKey)
            && defaults.integer(forKey: aiDataSharingConsentVersionKey) >= requiredVersion
    }

    func saveHasAcceptedAIDataSharing(_ hasAccepted: Bool, version: Int? = nil, acceptedAt: Date? = nil) {
        defaults.set(hasAccepted, forKey: hasAcceptedAIDataSharingKey)
        if hasAccepted {
            if let version {
                defaults.set(version, forKey: aiDataSharingConsentVersionKey)
            }
            if let acceptedAt {
                defaults.set(acceptedAt, forKey: aiDataSharingConsentAcceptedAtKey)
            }
        } else {
            defaults.removeObject(forKey: aiDataSharingConsentVersionKey)
            defaults.removeObject(forKey: aiDataSharingConsentAcceptedAtKey)
        }
    }

    func loadOrCreateInstallID() -> String {
        if let existingID = defaults.string(forKey: installIDKey),
           !existingID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return existingID
        }

        let installID = UUID().uuidString.lowercased()
        defaults.set(installID, forKey: installIDKey)
        return installID
    }

    func hasHandledProactiveNotification(id: String) -> Bool {
        loadHandledProactiveNotificationIDs().contains(id)
    }

    func markHandledProactiveNotification(id: String) {
        var ids = loadHandledProactiveNotificationIDs()
        ids.insert(id)
        save(ids, forKey: handledProactiveNotificationIDsKey)
    }

    func clear() {
        defaults.removeObject(forKey: profileKey)
        defaults.removeObject(forKey: messagesKey)
        defaults.removeObject(forKey: relationshipMemoryKey)
        defaults.removeObject(forKey: relationshipProgressKey)
        defaults.removeObject(forKey: settingsKey)
        defaults.removeObject(forKey: authSessionKey)
        defaults.removeObject(forKey: hasWatchedLaunchVideoKey)
        defaults.removeObject(forKey: hasAcceptedAIDataSharingKey)
        defaults.removeObject(forKey: aiDataSharingConsentVersionKey)
        defaults.removeObject(forKey: aiDataSharingConsentAcceptedAtKey)
        defaults.removeObject(forKey: handledProactiveNotificationIDsKey)
        defaults.removeObject(forKey: installIDKey)
    }

    private func loadHandledProactiveNotificationIDs() -> Set<String> {
        load(Set<String>.self, forKey: handledProactiveNotificationIDsKey) ?? []
    }

    private func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}
