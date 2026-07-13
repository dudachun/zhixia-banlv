import AVFoundation
import Foundation

struct VideoCallExpressionVideoTrigger: Equatable {
    let id: UUID
    let expression: CompanionExpression
}

@MainActor
final class VideoCallSessionController: ObservableObject {
    enum Phase: Equatable {
        case connecting
        case listening
        case recognizing
        case thinking
        case speaking
        case muted
        case error
    }

    @Published private(set) var phase: Phase = .connecting
    @Published private(set) var statusText = "正在接通知夏..."
    @Published private(set) var amplitude = 0.0
    @Published private(set) var lastUserText = ""
    @Published private(set) var lastCompanionText = ""
    @Published private(set) var displayedCompanionText = ""
    @Published private(set) var expression: CompanionExpression = .softSmile
    @Published private(set) var expressionVideoTrigger: VideoCallExpressionVideoTrigger?
    @Published var isMuted = false
    @Published var isSpeakerOn = true

    let startedAt = Date()

    private let recognizer = WhisperSpeechRecognizer()
    private weak var store: CompanionStore?
    private var hasStarted = false
    private var hasEnded = false
    private var startListeningTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var responseTask: Task<Void, Never>?
    private var subtitleTask: Task<Void, Never>?
    private var playbackRestartToken = 0
    private var videoCallHistory: [ChatMessage] = []
    private var hasPreparedForPresentation = false
    private var lastExpressionVideoTriggerDates: [String: Date] = [:]

    init() {
        recognizer.onStatusChanged = { [weak self] text in
            guard let self else { return }
            self.statusText = text
            if text.contains("识别") {
                self.phase = .recognizing
            } else if !self.isMuted && self.phase != .thinking && self.phase != .speaking {
                self.phase = .listening
            }
        }

        recognizer.onAmplitudeChanged = { [weak self] amplitude in
            self?.amplitude = amplitude
        }

        recognizer.onFinalTranscription = { [weak self] text in
            guard let self else { return }
            #if DEBUG
            print("ZhiXiaVideoCall recognized text: \(text)")
            #endif
            self.responseTask?.cancel()
            self.responseTask = Task {
                await self.handleRecognizedText(text)
            }
        }

        recognizer.onCoughDetected = { [weak self] in
            guard let self else { return }
            self.responseTask?.cancel()
            self.responseTask = Task {
                await self.handleCoughDetected()
            }
        }

        recognizer.onError = { [weak self] text in
            guard let self else { return }
            self.phase = .error
            self.expression = .worried
            self.expressionVideoTrigger = nil
            self.statusText = text
            self.scheduleListeningRestart(after: 1.1)
        }
    }

    var portraitPhase: CallSessionController.Phase {
        switch phase {
        case .connecting:
            return .idle
        case .listening:
            return .listening
        case .recognizing:
            return .recognizing
        case .thinking:
            return .thinking
        case .speaking:
            return .speaking
        case .muted:
            return .muted
        case .error:
            return .error
        }
    }

    func start(store: CompanionStore) {
        guard !hasStarted else { return }
        self.store = store
        hasStarted = true
        let shouldStartListeningImmediately = hasPreparedForPresentation
        recognizer.updateCompanionName(CompanionPersona.zhixia.displayName)
        phase = .connecting
        expression = .softSmile
        expressionVideoTrigger = nil
        statusText = "正在接通知夏..."
        displayedCompanionText = ""
        isSpeakerOn = true
        videoCallHistory = []
        lastExpressionVideoTriggerDates = [:]

        if ProcessInfo.processInfo.arguments.contains("-openVideoCallForVisualCheck") {
            phase = .speaking
            expression = .softSmile
            expressionVideoTrigger = nil
            statusText = "知夏正在和你视频说话..."
            lastCompanionText = "手机放那儿就好，我在这边看着你。"
            displayedCompanionText = lastCompanionText
            if let forcedExpression = Self.debugForcedExpressionVideo() {
                expression = forcedExpression
                expressionVideoTrigger = VideoCallExpressionVideoTrigger(id: UUID(), expression: forcedExpression)
            }
            return
        }

        try? ZhiXiaAudioSession.configureForCall(speakerOn: true)
        store.warmUpVoiceConnection()

        startListeningTask?.cancel()
        startListeningTask = Task { [weak self] in
            if !shouldStartListeningImmediately {
                try? await Task.sleep(for: .milliseconds(760))
            }
            await MainActor.run {
                guard let self, !self.hasEnded else { return }
                self.startListening()
            }
        }
    }

    func prepareForPresentation(store: CompanionStore) async {
        guard !hasStarted, !hasEnded else { return }
        self.store = store
        recognizer.updateCompanionName(CompanionPersona.zhixia.displayName)
        phase = .connecting
        expression = .softSmile
        expressionVideoTrigger = nil
        statusText = "正在接通知夏..."
        displayedCompanionText = ""
        isSpeakerOn = true
        videoCallHistory = []
        lastExpressionVideoTriggerDates = [:]

        guard store.currentPersona.id == .zhixia else {
            phase = .error
            expression = .worried
            expressionVideoTrigger = nil
            statusText = "第一版视频电话暂时只支持知夏。"
            return
        }

        try? ZhiXiaAudioSession.configureForCall(speakerOn: true)
        store.warmUpVoiceConnection()

        do {
            try await recognizer.prepareForListening(speakerOn: true)
            guard !hasEnded else { return }
            hasPreparedForPresentation = true
            statusText = "知夏已经接通了..."
        } catch {
            guard !hasEnded else { return }
            hasPreparedForPresentation = false
            phase = .error
            expression = .worried
            expressionVideoTrigger = nil
            statusText = error.localizedDescription
        }
    }

    func end() {
        guard hasStarted, !hasEnded else { return }
        hasEnded = true
        startListeningTask?.cancel()
        startListeningTask = nil
        restartTask?.cancel()
        restartTask = nil
        responseTask?.cancel()
        responseTask = nil
        subtitleTask?.cancel()
        subtitleTask = nil
        recognizer.stopListening()
        store?.recordVideoCall(startedAt: startedAt)
        store?.stopVoicePlayback()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func toggleMute() {
        isMuted.toggle()
        if isMuted {
            restartTask?.cancel()
            restartTask = nil
            recognizer.stopListening()
            amplitude = 0
            phase = .muted
            expression = .neutral
            expressionVideoTrigger = nil
            statusText = "麦克风已关闭"
        } else {
            startListening()
        }
    }

    func toggleSpeaker() {
        isSpeakerOn.toggle()
        try? ZhiXiaAudioSession.configureForCall(speakerOn: isSpeakerOn)
        recognizer.updateSpeakerRoute(isSpeakerOn: isSpeakerOn)
    }

    private func startListening() {
        guard !hasEnded else { return }
        guard !isMuted else { return }
        guard store?.currentPersona.id == .zhixia else {
            phase = .error
            expression = .worried
            statusText = "第一版视频电话暂时只支持知夏。"
            return
        }

        phase = .listening
        expression = .listening
        expressionVideoTrigger = nil
        statusText = "知夏在听你说话..."
        recognizer.startListening(speakerOn: isSpeakerOn)
    }

    private func handleRecognizedText(_ text: String) async {
        guard !hasEnded, !Task.isCancelled else { return }
        guard !isMuted else { return }
        guard let store else {
            phase = .error
            expression = .worried
            statusText = "视频电话还没有准备好。"
            return
        }

        restartTask?.cancel()
        restartTask = nil
        amplitude = 0
        lastUserText = text
        displayedCompanionText = ""
        phase = .thinking
        expression = .thinking
        expressionVideoTrigger = nil
        statusText = "知夏正在看着你想怎么说..."

        do {
            let playbackToken = nextPlaybackRestartToken()
            let result = try await store.respondToVideoCallUtterance(
                text,
                callHistory: videoCallHistory,
                speakerOn: isSpeakerOn,
                onPlaybackFinished: { [weak self] in
                    Task { @MainActor in
                        self?.restartListeningAfterPlayback(token: playbackToken)
                    }
                }
            )
            guard !hasEnded, !Task.isCancelled else { return }
            lastCompanionText = result.replyText
            appendVideoCallHistory(userText: text, replyText: result.replyText)
            let oneShotExpression = expressionVideoTriggerIfAllowed(
                userText: text,
                replyText: result.replyText,
                expression: result.expression
            )
            phase = .speaking
            expression = VideoCallExpressionTriggerPolicy.videoExpression(
                for: result.expression,
                triggeredExpression: oneShotExpression
            )
            expressionVideoTrigger = oneShotExpression.map {
                VideoCallExpressionVideoTrigger(id: UUID(), expression: $0)
            }
            statusText = "知夏正在和你视频说话..."
            animateSubtitle(text: result.replyText, duration: result.audioDuration)
            scheduleListeningRestart(after: result.audioDuration + 0.08, token: playbackToken)
        } catch {
            guard !hasEnded, !Task.isCancelled else { return }
            #if DEBUG
            print("ZhiXiaVideoCall response failed: \(error)")
            #endif

            let fallbackText = "我刚刚卡了一下，但我听见你了。再跟我说一遍，好不好？"
            lastCompanionText = fallbackText
            phase = .speaking
            expression = .worried
            expressionVideoTrigger = nil
            statusText = "知夏刚刚卡了一下。"
            animateSubtitle(text: fallbackText, duration: 2.8)
            scheduleListeningRestart(after: 2.9)
        }
    }

    private func appendVideoCallHistory(userText: String, replyText: String) {
        videoCallHistory.append(ChatMessage(speaker: .user, text: userText))
        videoCallHistory.append(ChatMessage(speaker: .companion, text: replyText))
        if videoCallHistory.count > 12 {
            videoCallHistory = Array(videoCallHistory.suffix(12))
        }
    }

    private func expressionVideoTriggerIfAllowed(
        userText: String,
        replyText: String,
        expression: CompanionExpression,
        now: Date = Date()
    ) -> CompanionExpression? {
        guard let oneShotExpression = VideoCallExpressionTriggerPolicy.oneShotExpression(
            userText: userText,
            replyText: replyText,
            expression: expression
        ) else {
            return nil
        }

        if let lastAnyTrigger = lastExpressionVideoTriggerDates.values.max(),
           now.timeIntervalSince(lastAnyTrigger) < 24 {
            return nil
        }

        let triggerKey = oneShotExpression.rawValue
        if let lastSameTrigger = lastExpressionVideoTriggerDates[triggerKey],
           now.timeIntervalSince(lastSameTrigger) < 90 {
            return nil
        }

        lastExpressionVideoTriggerDates[triggerKey] = now
        return oneShotExpression
    }

    private func handleCoughDetected() async {
        guard !hasEnded, !Task.isCancelled else { return }
        guard !isMuted else { return }
        guard phase == .listening || phase == .recognizing else { return }
        guard let store else { return }

        restartTask?.cancel()
        restartTask = nil
        recognizer.stopListening()
        amplitude = 0
        displayedCompanionText = ""
        phase = .thinking
        expression = .worried
        expressionVideoTrigger = nil
        statusText = "知夏好像听见你咳嗽了..."

        let careText = "你刚刚是不是咳嗽了？先别急着说话，喝口水，好不好？我在这边看着你。"
        do {
            let playbackToken = nextPlaybackRestartToken()
            let result = try await store.speakCallInterjection(
                careText,
                expression: .worried,
                speakerOn: isSpeakerOn,
                onPlaybackFinished: { [weak self] in
                    Task { @MainActor in
                        self?.restartListeningAfterPlayback(token: playbackToken)
                    }
                }
            )
            guard !hasEnded, !Task.isCancelled else { return }
            lastCompanionText = result.replyText
            phase = .speaking
            expression = .worried
            expressionVideoTrigger = nil
            statusText = "知夏正在轻声提醒你..."
            animateSubtitle(text: result.replyText, duration: result.audioDuration)
            scheduleListeningRestart(after: result.audioDuration + 0.08, token: playbackToken)
        } catch {
            guard !hasEnded, !Task.isCancelled else { return }
            lastCompanionText = careText
            phase = .speaking
            expression = .worried
            expressionVideoTrigger = nil
            statusText = "知夏有点担心你。"
            animateSubtitle(text: careText, duration: 2.6)
            scheduleListeningRestart(after: 2.8)
        }
    }

    private func scheduleListeningRestart(after seconds: TimeInterval, token: Int? = nil) {
        guard !hasEnded else { return }
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            let nanoseconds = UInt64(max(0.08, seconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            await MainActor.run {
                guard let self, self.hasStarted, !self.hasEnded, !self.isMuted else { return }
                if let token, token != self.playbackRestartToken { return }
                self.startListening()
            }
        }
    }

    private func nextPlaybackRestartToken() -> Int {
        playbackRestartToken += 1
        return playbackRestartToken
    }

    private static func debugForcedExpressionVideo(arguments: [String] = ProcessInfo.processInfo.arguments) -> CompanionExpression? {
        if let argument = arguments.first(where: { $0.hasPrefix("-forceVideoCallExpressionVideo=") }) {
            let rawValue = String(argument.dropFirst("-forceVideoCallExpressionVideo=".count))
            return CompanionExpression(rawValue: rawValue)
        }

        guard let flagIndex = arguments.firstIndex(of: "-forceVideoCallExpressionVideo") else { return nil }
        let valueIndex = arguments.index(after: flagIndex)
        guard arguments.indices.contains(valueIndex) else { return nil }
        return CompanionExpression(rawValue: arguments[valueIndex])
    }

    private func restartListeningAfterPlayback(token: Int) {
        guard hasStarted, !hasEnded, !isMuted else { return }
        guard token == playbackRestartToken else { return }
        restartTask?.cancel()
        restartTask = nil
        #if DEBUG
        print("ZhiXiaVideoCall playback finished; restarting listening")
        #endif
        startListening()
    }

    private func animateSubtitle(text: String, duration: TimeInterval) {
        subtitleTask?.cancel()
        displayedCompanionText = ""

        let sanitized = SpeechTextSanitizer.removeStageDirections(from: text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let characters = Array(sanitized)
        guard !characters.isEmpty else { return }

        let animationDuration = max(0.8, duration)
        let secondsPerCharacter = animationDuration / Double(characters.count)
        let nanosecondsPerCharacter = UInt64(max(0.018, secondsPerCharacter) * 1_000_000_000)

        subtitleTask = Task { [weak self] in
            var currentText = ""
            for character in characters {
                guard !Task.isCancelled else { return }
                currentText.append(character)

                await MainActor.run {
                    guard let self, !self.hasEnded else { return }
                    self.displayedCompanionText = currentText
                }

                try? await Task.sleep(nanoseconds: nanosecondsPerCharacter)
            }

            await MainActor.run {
                guard let self, !self.hasEnded else { return }
                self.displayedCompanionText = sanitized
                self.subtitleTask = nil
            }
        }
    }
}

private enum VideoCallExpressionTriggerPolicy {
    static func videoExpression(
        for expression: CompanionExpression,
        triggeredExpression: CompanionExpression?
    ) -> CompanionExpression {
        switch expression {
        case .neutral:
            return .softSmile
        case .shy where triggeredExpression != .shy:
            return .softSmile
        default:
            return expression
        }
    }

    static func oneShotExpression(
        userText: String,
        replyText: String,
        expression: CompanionExpression
    ) -> CompanionExpression? {
        let normalizedUser = normalize(userText)
        let normalizedReply = normalize(replyText)
        let combined = normalizedUser + normalizedReply

        if shouldTriggerLoving(
            expression: expression,
            normalizedUser: normalizedUser,
            normalizedReply: normalizedReply,
            combined: combined
        ) {
            return .loving
        }

        if shouldTriggerShy(
            expression: expression,
            normalizedUser: normalizedUser,
            normalizedReply: normalizedReply,
            combined: combined
        ) {
            return .shy
        }

        if shouldTriggerHappy(expression: expression, combined: combined) {
            return .happy
        }

        if shouldTriggerWorried(expression: expression, combined: combined) {
            return .worried
        }

        if shouldTriggerPout(expression: expression, combined: combined) {
            return .pout
        }

        return nil
    }

    private static func shouldTriggerShy(
        expression: CompanionExpression,
        normalizedUser: String,
        normalizedReply: String,
        combined: String
    ) -> Bool {
        guard expression == .shy || expression == .loving else { return false }

        if combined.containsAny([
            "害羞", "脸红", "耳朵红", "不好意思", "脸烫", "脸热",
            "心跳好快", "心跳加速", "害臊", "羞"
        ]) {
            return true
        }

        if normalizedUser.containsAny([
            "亲亲", "亲你", "亲一下", "吻你", "抱紧你", "抱抱你",
            "想亲", "贴贴", "老婆", "女朋友", "做我女朋友",
            "我喜欢你", "喜欢知夏"
        ]) {
            return true
        }

        if normalizedReply.containsAny([
            "被你这么说", "你这么说", "你这样说", "被你夸",
            "说得我", "夸得我"
        ]) && combined.containsAny([
            "好看", "漂亮", "可爱", "喜欢", "心动"
        ]) {
            return true
        }

        return false
    }

    private static func shouldTriggerHappy(expression: CompanionExpression, combined: String) -> Bool {
        guard [.happy, .playful].contains(expression) else { return false }
        return combined.containsAny([
            "哈哈", "嘿嘿", "笑死", "好好笑", "逗我", "被你逗",
            "开心", "太好了", "好棒", "奖励你", "真会说", "笑出来"
        ])
    }

    private static func shouldTriggerWorried(expression: CompanionExpression, combined: String) -> Bool {
        guard [.worried, .tearful].contains(expression) else { return false }
        return combined.containsAny([
            "想哭", "哭了", "眼泪", "崩溃", "难受", "不舒服", "咳嗽",
            "嗓子", "失眠", "睡不着", "害怕", "焦虑", "好累", "累了",
            "心疼", "陪陪我", "别怕"
        ])
    }

    private static func shouldTriggerPout(expression: CompanionExpression, combined: String) -> Bool {
        guard [.pout, .annoyed].contains(expression) else { return false }
        return combined.containsAny([
            "你坏", "哼", "不理你", "才不是", "吃醋", "别的女生",
            "别的女孩", "敷衍我", "忘了我", "不喜欢我", "生气了",
            "气鼓鼓", "委屈"
        ])
    }

    private static func shouldTriggerLoving(
        expression: CompanionExpression,
        normalizedUser: String,
        normalizedReply: String,
        combined: String
    ) -> Bool {
        guard expression == .loving || expression == .shy || expression == .softSmile else { return false }
        if combined.containsAny([
            "亲亲", "亲你", "吻你", "害羞", "脸红", "老婆"
        ]) {
            return false
        }

        if normalizedUser.containsAny([
            "我爱你", "爱你", "你对我很重要", "你很重要", "我需要你",
            "不要离开我", "别离开我", "一直陪着我", "想你了"
        ]) {
            return true
        }

        return normalizedReply.containsAny([
            "我也爱你", "你对我很重要", "你很重要", "我会一直陪",
            "我在这里", "只偏心你", "舍不得你", "认真地喜欢你",
            "我会记得你", "我想靠近你"
        ])
    }

    private static func normalize(_ text: String) -> String {
        text
            .lowercased()
            .filter { !$0.isWhitespace && !$0.isPunctuation }
    }
}

private extension String {
    func containsAny(_ keywords: [String]) -> Bool {
        keywords.contains { contains($0) }
    }
}
