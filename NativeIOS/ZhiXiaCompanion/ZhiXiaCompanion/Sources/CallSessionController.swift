import AVFoundation
import Foundation

@MainActor
final class CallSessionController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case listening
        case recognizing
        case thinking
        case speaking
        case muted
        case error

        var label: String {
            switch self {
            case .idle:
                "正在接通..."
            case .listening:
                "我在听你说话..."
            case .recognizing:
                "正在识别你刚才说的话..."
            case .thinking:
                CompanionPersona.zhixia.callThinkingText
            case .speaking:
                CompanionPersona.zhixia.callSpeakingText
            case .muted:
                "你已静音"
            case .error:
                "刚刚卡了一下"
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var statusText = "正在接通..."
    @Published private(set) var amplitude = 0.0
    @Published private(set) var lastUserText = ""
    @Published private(set) var lastCompanionText = ""
    @Published private(set) var displayedCompanionText = ""
    @Published private(set) var expression: CompanionExpression = .neutral
    @Published var isMuted = false
    @Published var isSpeakerOn = true

    let startedAt = Date()

    private let recognizer = WhisperSpeechRecognizer()
    private weak var store: CompanionStore?
    private var hasStarted = false
    private var hasEnded = false
    private var callHistory: [ChatMessage] = []
    private var restartTask: Task<Void, Never>?
    private var responseTask: Task<Void, Never>?
    private var subtitleTask: Task<Void, Never>?
    private var lastCoughCareAt: Date?
    private var playbackRestartToken = 0

    init() {
        recognizer.onStatusChanged = { [weak self] text in
            guard let self else { return }
            self.statusText = text
            if text.contains("识别") {
                self.phase = .recognizing
            } else if !self.isMuted {
                self.phase = .listening
            }
        }

        recognizer.onAmplitudeChanged = { [weak self] amplitude in
            self?.amplitude = amplitude
        }

        recognizer.onFinalTranscription = { [weak self] text in
            guard let self else { return }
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
            self.statusText = text
            self.scheduleListeningRestart(after: 1.1)
        }
    }

    private func handleCoughDetected() async {
        guard !hasEnded, !Task.isCancelled else { return }
        guard !isMuted else { return }
        guard phase == .listening || phase == .recognizing else { return }

        let now = Date()
        if let lastCoughCareAt, now.timeIntervalSince(lastCoughCareAt) < 12 {
            return
        }
        lastCoughCareAt = now

        guard let store else {
            phase = .error
            expression = .worried
            statusText = "我刚刚好像听见你咳嗽了。"
            scheduleListeningRestart(after: 1.2)
            return
        }

        restartTask?.cancel()
        restartTask = nil
        subtitleTask?.cancel()
        subtitleTask = nil
        recognizer.stopListening()
        amplitude = 0
        displayedCompanionText = ""
        phase = .thinking
        expression = .worried
            statusText = persona.callCoughText

        let careText = Self.coughCareTexts.randomElement()
            ?? "你刚刚是不是咳嗽了？先别急着说话，喝口水，好不好？我在这儿等你。"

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
            expression = result.expression
            statusText = label(for: .speaking)
            animateSubtitle(text: result.replyText, duration: result.audioDuration)
            scheduleListeningRestart(after: result.audioDuration + 0.08, token: playbackToken)
        } catch {
            guard !hasEnded, !Task.isCancelled else { return }
            lastCompanionText = careText
            phase = .speaking
            expression = .worried
            statusText = "我听见你咳嗽了。"
            animateSubtitle(text: careText, duration: 2.6)
            scheduleListeningRestart(after: 3.0)
        }
    }

    private static let coughCareTexts = [
        "你刚刚是不是咳嗽了？先别急着说话，喝口水，好不好？我在这儿等你。",
        "我听见你咳嗽了。嗓子不舒服的话先缓一下，慢慢呼吸，我不催你。",
        "咳得我有点担心。你先停一下，喝一点温水，等舒服一点再跟我说。"
    ]

    func start(store: CompanionStore) {
        guard !hasStarted else { return }
        self.store = store
        hasStarted = true
        recognizer.updateCompanionName(store.currentPersona.displayName)
        phase = .idle
        statusText = "正在接通..."
        displayedCompanionText = ""
        expression = store.relationshipProgress.stage.restingExpression
        isSpeakerOn = true
        try? ZhiXiaAudioSession.configureForCall(speakerOn: true)
        store.warmUpVoiceConnection()
        startListening()
    }

    func end() {
        guard hasStarted, !hasEnded else { return }
        hasEnded = true
        restartTask?.cancel()
        restartTask = nil
        responseTask?.cancel()
        responseTask = nil
        subtitleTask?.cancel()
        subtitleTask = nil
        recognizer.stopListening()
        store?.recordCall(startedAt: startedAt)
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
            statusText = Phase.muted.label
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
        phase = .listening
        expression = .listening
        statusText = label(for: .listening)
        recognizer.startListening(speakerOn: isSpeakerOn)
    }

    private func handleRecognizedText(_ text: String) async {
        guard !hasEnded, !Task.isCancelled else { return }
        guard !isMuted else { return }
        guard let store else {
            phase = .error
            statusText = "通话还没有准备好。"
            return
        }

        restartTask?.cancel()
        restartTask = nil
        amplitude = 0
        lastUserText = text
        displayedCompanionText = ""
        phase = .thinking
        expression = .thinking
        statusText = label(for: .thinking)

        do {
            let playbackToken = nextPlaybackRestartToken()
            let result = try await store.respondToCallUtterance(
                text,
                callHistory: callHistory,
                speakerOn: isSpeakerOn,
                onPlaybackFinished: { [weak self] in
                    Task { @MainActor in
                        self?.restartListeningAfterPlayback(token: playbackToken)
                    }
                }
            )
            guard !hasEnded, !Task.isCancelled else { return }
            lastCompanionText = result.replyText
            callHistory.append(ChatMessage(speaker: .user, text: text))
            callHistory.append(ChatMessage(speaker: .companion, text: result.replyText))
            phase = .speaking
            expression = result.expression
            statusText = label(for: .speaking)
            animateSubtitle(text: result.replyText, duration: result.audioDuration)
            scheduleListeningRestart(after: result.audioDuration + 0.08, token: playbackToken)
        } catch {
            phase = .error
            expression = .worried
            statusText = persona.callErrorText
            scheduleListeningRestart(after: 1.2)
        }
    }

    private var persona: CompanionPersona {
        store?.currentPersona ?? .zhixia
    }

    private func label(for phase: Phase) -> String {
        switch phase {
        case .thinking:
            return persona.callThinkingText
        case .speaking:
            return persona.callSpeakingText
        default:
            return phase.label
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

    private func restartListeningAfterPlayback(token: Int) {
        guard hasStarted, !hasEnded, !isMuted else { return }
        guard token == playbackRestartToken else { return }
        restartTask?.cancel()
        restartTask = nil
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
