import AVFoundation
import Foundation

final class WhisperSpeechRecognizer {
    var onStatusChanged: ((String) -> Void)?
    var onAmplitudeChanged: ((Double) -> Void)?
    var onFinalTranscription: ((String) -> Void)?
    var onCoughDetected: (() -> Void)?
    var onError: ((String) -> Void)?

    private enum Config {
        static let sampleRate: Double = 16_000
        static let sampleWindow = 512
        static let silenceFinalizeSeconds = 1.55
        static let shortUtteranceSilenceFinalizeSeconds = 1.35
        static let voiceAmplitudeThreshold = 0.045
        static let minimumVoiceStartSeconds = 0.22
        static let preSpeechSeconds = 0.36
        static let minimumSpeechSeconds = 0.42
        static let maxUtteranceSeconds = 45.0
        static let coughAmplitudeThreshold = 0.22
        static let coughPeakThreshold: Float = 0.26
        static let coughEndAmplitudeThreshold = 0.12
        static let coughMinimumSeconds = 0.16
        static let coughMaximumSeconds = 1.05
        static let coughReleaseSeconds = 0.24
        static let coughCooldownSeconds = 24.0
        static let quietBeforeCoughCandidateSeconds = 0.35
        static let language = "zh"
        static let initialPrompt = "以下是一段中文和 English 混合的自然口语对话。请保留英文单词，不要把英文翻译成中文。"
    }

    private struct AudioFrameMetrics {
        let amplitude: Double
        let peak: Float
        let zeroCrossingRate: Double
        let crestFactor: Double

        var looksLikeCoughBurst: Bool {
            guard amplitude >= Config.coughAmplitudeThreshold,
                  peak >= Config.coughPeakThreshold else {
                return false
            }

            return zeroCrossingRate >= 0.08 || crestFactor >= 5.2
        }
    }

    private let engine = AVAudioEngine()
    private let recognitionQueue = DispatchQueue(label: "com.zhixia.whisper.recognition", qos: .userInitiated)
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Config.sampleRate,
        channels: 1,
        interleaved: false
    )!

    private var bridge: WhisperBridge?
    private var converter: AVAudioConverter?
    private var hasInstalledTap = false

    private var utteranceSamples: [Float] = []
    private var preSpeechSamples: [Float] = []
    private var maxPreSpeechSamples = Int(Config.preSpeechSeconds * Config.sampleRate)
    private var hasHeardVoice = false
    private var isListening = false
    private var isFinalizing = false
    private var generation = 0
    private var lastVoiceAt = CACurrentMediaTime()
    private var voiceCandidateStartedAt: CFTimeInterval?
    private var speakerOn = true
    private var coughCandidateStartedAt: CFTimeInterval?
    private var coughCandidateLastLoudAt: CFTimeInterval?
    private var coughCandidatePeak: Float = 0
    private var coughCandidateMaxAmplitude = 0.0
    private var coughCandidateFrames = 0
    private var coughCandidateNoisyFrames = 0
    private var lastCoughDetectedAt: CFTimeInterval = -Config.coughCooldownSeconds
    private var companionName = CompanionPersona.zhixia.displayName

    func updateCompanionName(_ name: String) {
        recognitionQueue.async {
            self.companionName = name
        }
    }

    func prepareForListening(speakerOn: Bool = true) async throws {
        try await withCheckedThrowingContinuation { continuation in
            requestMicrophonePermission { [weak self] granted in
                guard let self else {
                    continuation.resume()
                    return
                }

                guard granted else {
                    let error = NSError(
                        domain: "WhisperSpeechRecognizer",
                        code: 4,
                        userInfo: [NSLocalizedDescriptionKey: "需要打开麦克风权限，\(self.companionName)才能听见你。"]
                    )
                    self.emitError(error.localizedDescription)
                    continuation.resume(throwing: error)
                    return
                }

                self.recognitionQueue.async {
                    self.speakerOn = speakerOn
                    self.emitStatus("正在准备 Whisper...")

                    do {
                        try self.ensureBridge()
                    } catch {
                        self.emitError("Whisper 没有准备好：\(error.localizedDescription)")
                        continuation.resume(throwing: error)
                        return
                    }

                    DispatchQueue.main.async {
                        do {
                            try ZhiXiaAudioSession.configureForCall(speakerOn: speakerOn)
                            continuation.resume()
                        } catch {
                            self.emitError("通话音频没有准备好：\(error.localizedDescription)")
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    func startListening(speakerOn: Bool = true) {
        requestMicrophonePermission { [weak self] granted in
            guard let self else { return }
            guard granted else {
                self.emitError("需要打开麦克风权限，\(self.companionName)才能听见你。")
                return
            }

            self.recognitionQueue.async {
                self.generation += 1
                self.speakerOn = speakerOn
                let currentGeneration = self.generation
                self.isFinalizing = false
                self.resetBuffers()
                self.emitStatus("正在准备 Whisper...")

                do {
                    try self.ensureBridge()
                } catch {
                    self.emitError("Whisper 没有准备好：\(error.localizedDescription)")
                    return
                }

                DispatchQueue.main.async {
                    do {
                        try self.startAudioEngine(generation: currentGeneration)
                    } catch {
                        self.emitError("麦克风启动失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func updateSpeakerRoute(isSpeakerOn: Bool) {
        recognitionQueue.async {
            self.speakerOn = isSpeakerOn
        }

        DispatchQueue.main.async {
            try? ZhiXiaAudioSession.configureForCall(speakerOn: isSpeakerOn)
        }
    }

    func stopListening() {
        recognitionQueue.async {
            self.generation += 1
            self.isListening = false
            self.isFinalizing = false
            self.resetBuffers()
            self.emitAmplitude(0)

            DispatchQueue.main.async {
                self.stopAudioEngine()
            }
        }
    }

    private func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            completion(true)
        case .denied:
            completion(false)
        case .undetermined:
            session.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    completion(granted)
                }
            }
        @unknown default:
            completion(false)
        }
    }

    private func startAudioEngine(generation currentGeneration: Int) throws {
        let shouldStart = recognitionQueue.sync {
            currentGeneration == generation
        }
        guard shouldStart else { return }

        let shouldUseSpeaker = recognitionQueue.sync {
            speakerOn
        }
        try ZhiXiaAudioSession.configureForCall(speakerOn: shouldUseSpeaker)

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(
                domain: "WhisperSpeechRecognizer",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "没有检测到可用的麦克风输入。"]
            )
        }

        converter = AVAudioConverter(from: inputFormat, to: outputFormat)
        guard converter != nil else {
            throw NSError(
                domain: "WhisperSpeechRecognizer",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "麦克风音频格式转换失败。"]
            )
        }

        if engine.isRunning, hasInstalledTap {
            recognitionQueue.sync {
                isListening = true
                isFinalizing = false
                resetBuffers()
                emitStatus("我在听你说话...")
            }
            return
        }

        stopAudioEngine()

        recognitionQueue.sync {
            isListening = true
            isFinalizing = false
            resetBuffers()
            emitStatus("我在听你说话...")
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.recognitionQueue.async {
                self.process(buffer: buffer)
            }
        }
        hasInstalledTap = true

        engine.prepare()
        try engine.start()
    }

    private func stopAudioEngine() {
        if hasInstalledTap {
            engine.inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }

        if engine.isRunning {
            engine.stop()
        }
    }

    private func ensureBridge() throws {
        if bridge != nil {
            return
        }

        guard let modelURL = Bundle.main.url(forResource: "ggml-small", withExtension: "bin") else {
            throw NSError(
                domain: "WhisperSpeechRecognizer",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "App 包里没有找到 ggml-small.bin。"]
            )
        }

        bridge = try WhisperBridge(modelPath: modelURL.path, useGPU: true)
    }

    private func process(buffer: AVAudioPCMBuffer) {
        guard isListening, !isFinalizing else { return }
        guard let samples = convertToWhisperSamples(buffer), !samples.isEmpty else { return }
        process(samples: samples)
    }

    private func convertToWhisperSamples(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard let converter else { return nil }

        let inputDuration = Double(buffer.frameLength) / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(inputDuration * Config.sampleRate) + 16)
        guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            return nil
        }

        var didProvideInput = false
        var converterError: NSError?
        converter.convert(to: convertedBuffer, error: &converterError) { _, status in
            if didProvideInput {
                status.pointee = .noDataNow
                return nil
            }

            didProvideInput = true
            status.pointee = .haveData
            return buffer
        }

        guard converterError == nil,
              let channelData = convertedBuffer.floatChannelData?[0],
              convertedBuffer.frameLength > 0 else {
            return nil
        }

        let count = Int(convertedBuffer.frameLength)
        return Array(UnsafeBufferPointer(start: channelData, count: count))
    }

    private func process(samples: [Float]) {
        let metrics = audioFrameMetrics(from: samples)
        let amplitude = metrics.amplitude
        emitAmplitude(amplitude)

        let now = CACurrentMediaTime()
        if updateCoughDetector(metrics: metrics, now: now) {
            return
        }

        let hasVoiceNow = amplitude >= Config.voiceAmplitudeThreshold
        if hasVoiceNow {
            if !hasHeardVoice {
                if voiceCandidateStartedAt == nil {
                    voiceCandidateStartedAt = now
                }

                guard let candidateStart = voiceCandidateStartedAt,
                      now - candidateStart >= Config.minimumVoiceStartSeconds else {
                    addPreSpeech(samples)
                    return
                }

                utteranceSamples = preSpeechSamples
            }

            hasHeardVoice = true
            lastVoiceAt = now
        } else if !hasHeardVoice {
            voiceCandidateStartedAt = nil
        }

        if hasHeardVoice {
            utteranceSamples.append(contentsOf: samples)
        } else {
            addPreSpeech(samples)
        }

        guard hasHeardVoice else { return }

        let utteranceSeconds = Double(utteranceSamples.count) / Config.sampleRate
        let silenceSeconds = utteranceSeconds < 1.2
            ? Config.shortUtteranceSilenceFinalizeSeconds
            : Config.silenceFinalizeSeconds

        if now - lastVoiceAt >= silenceSeconds || utteranceSeconds >= Config.maxUtteranceSeconds {
            finalizeCurrentUtterance()
        }
    }

    private func audioFrameMetrics(from samples: [Float]) -> AudioFrameMetrics {
        let windowCount = min(samples.count, Config.sampleWindow)
        let windowStart = max(0, samples.count - windowCount)
        let windowSamples = Array(samples[windowStart..<samples.count])

        var sum = 0.0
        var peak: Float = 0
        var zeroCrossings = 0
        var previousSample: Float?

        for sample in windowSamples {
            sum += Double(sample * sample)
            peak = max(peak, abs(sample))

            if let previousSample,
               (previousSample < 0 && sample >= 0) || (previousSample >= 0 && sample < 0) {
                zeroCrossings += 1
            }
            previousSample = sample
        }

        let rms = windowCount > 0 ? sqrt(sum / Double(windowCount)) : 0
        let amplitude = min(1.0, rms * 12.0)
        let zeroCrossingRate = windowCount > 1 ? Double(zeroCrossings) / Double(windowCount - 1) : 0
        let crestFactor = rms > 0.0001 ? Double(peak) / rms : 0

        return AudioFrameMetrics(
            amplitude: amplitude,
            peak: peak,
            zeroCrossingRate: zeroCrossingRate,
            crestFactor: crestFactor
        )
    }

    private func updateCoughDetector(metrics: AudioFrameMetrics, now: CFTimeInterval) -> Bool {
        let hasQuietContext = !hasHeardVoice
            && voiceCandidateStartedAt == nil
            && now - lastVoiceAt >= Config.quietBeforeCoughCandidateSeconds
        let canStartCoughCandidate = hasQuietContext || coughCandidateStartedAt != nil
        let isLoudEnoughToContinue = metrics.amplitude >= Config.coughEndAmplitudeThreshold

        if canStartCoughCandidate && metrics.looksLikeCoughBurst {
            if coughCandidateStartedAt == nil {
                coughCandidateStartedAt = now
                coughCandidateFrames = 0
                coughCandidateNoisyFrames = 0
                coughCandidatePeak = 0
                coughCandidateMaxAmplitude = 0
            }

            coughCandidateLastLoudAt = now
            coughCandidateFrames += 1
            coughCandidatePeak = max(coughCandidatePeak, metrics.peak)
            coughCandidateMaxAmplitude = max(coughCandidateMaxAmplitude, metrics.amplitude)
            if metrics.zeroCrossingRate >= 0.055 || metrics.crestFactor >= 4.0 {
                coughCandidateNoisyFrames += 1
            }
            return false
        }

        guard let startedAt = coughCandidateStartedAt else {
            return false
        }

        if isLoudEnoughToContinue {
            coughCandidateFrames += 1
            coughCandidatePeak = max(coughCandidatePeak, metrics.peak)
            coughCandidateMaxAmplitude = max(coughCandidateMaxAmplitude, metrics.amplitude)
            if metrics.zeroCrossingRate >= 0.055 || metrics.crestFactor >= 4.0 {
                coughCandidateNoisyFrames += 1
            }
        }

        let lastLoudAt = coughCandidateLastLoudAt ?? startedAt
        let candidateSeconds = max(0, lastLoudAt - startedAt)
        let shouldEvaluate = now - lastLoudAt >= Config.coughReleaseSeconds
            || now - startedAt >= Config.coughMaximumSeconds

        guard shouldEvaluate else {
            return false
        }

        let detected = isCoughCandidateDetected(duration: candidateSeconds, now: now)
        resetCoughCandidate()

        if detected {
            resetBuffers()
            emitAmplitude(0)
            emitCoughDetected()
            return true
        }

        return false
    }

    private func isCoughCandidateDetected(duration: TimeInterval, now: CFTimeInterval) -> Bool {
        guard now - lastCoughDetectedAt >= Config.coughCooldownSeconds,
              duration >= Config.coughMinimumSeconds,
              duration <= Config.coughMaximumSeconds,
              coughCandidatePeak >= Config.coughPeakThreshold,
              coughCandidateMaxAmplitude >= Config.coughAmplitudeThreshold,
              coughCandidateFrames >= 3 else {
            return false
        }

        let noisyRatio = Double(coughCandidateNoisyFrames) / Double(max(1, coughCandidateFrames))
        guard noisyRatio >= 0.55 else {
            return false
        }

        lastCoughDetectedAt = now
        return true
    }

    private func resetCoughCandidate() {
        coughCandidateStartedAt = nil
        coughCandidateLastLoudAt = nil
        coughCandidatePeak = 0
        coughCandidateMaxAmplitude = 0
        coughCandidateFrames = 0
        coughCandidateNoisyFrames = 0
    }

    private func finalizeCurrentUtterance() {
        guard !isFinalizing, hasHeardVoice else { return }

        let currentGeneration = generation
        let samples = utteranceSamples
        let speechSeconds = Double(samples.count) / Config.sampleRate
        resetBuffers()

        guard speechSeconds >= Config.minimumSpeechSeconds else {
            return
        }

        isListening = false
        isFinalizing = true
        emitAmplitude(0)
        emitStatus("正在识别你刚才说的话...")

        do {
            try ensureBridge()
            let recognizedText = try transcribe(samples: samples)
            guard currentGeneration == generation else { return }

            isFinalizing = false
            let sanitized = sanitizeRecognitionText(recognizedText)
            guard !sanitized.isEmpty else {
                emitError("这句话没有识别清楚，请再说一遍。")
                return
            }

            DispatchQueue.main.async {
                self.onFinalTranscription?(sanitized)
            }
        } catch {
            guard currentGeneration == generation else { return }
            isFinalizing = false
            emitError("Whisper 识别失败：\(error.localizedDescription)")
        }
    }

    private func transcribe(samples: [Float]) throws -> String {
        guard let bridge else {
            throw NSError(
                domain: "WhisperSpeechRecognizer",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Whisper 尚未加载。"]
            )
        }

        let sampleData = samples.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else {
                return Data()
            }

            return Data(
                bytes: baseAddress,
                count: buffer.count * MemoryLayout<Float>.size
            )
        }

        return try bridge.transcribeFloatSamples(
            sampleData,
            language: Config.language,
            initialPrompt: Config.initialPrompt
        )
    }

    private func addPreSpeech(_ samples: [Float]) {
        preSpeechSamples.append(contentsOf: samples)
        if preSpeechSamples.count > maxPreSpeechSamples {
            preSpeechSamples.removeFirst(preSpeechSamples.count - maxPreSpeechSamples)
        }
    }

    private func resetBuffers() {
        utteranceSamples.removeAll(keepingCapacity: true)
        preSpeechSamples.removeAll(keepingCapacity: true)
        hasHeardVoice = false
        voiceCandidateStartedAt = nil
        lastVoiceAt = CACurrentMediaTime()
        resetCoughCandidate()
    }

    private func sanitizeRecognitionText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let silenceTokens: Set<String> = ["[BLANK_AUDIO]", "(silence)", "[Silence]", "[silence]"]
        return silenceTokens.contains(trimmed) ? "" : trimmed
    }

    private func emitStatus(_ text: String) {
        DispatchQueue.main.async {
            self.onStatusChanged?(text)
        }
    }

    private func emitAmplitude(_ amplitude: Double) {
        DispatchQueue.main.async {
            self.onAmplitudeChanged?(amplitude)
        }
    }

    private func emitCoughDetected() {
        DispatchQueue.main.async {
            self.onCoughDetected?()
        }
    }

    private func emitError(_ text: String) {
        DispatchQueue.main.async {
            self.onError?(text)
        }
    }
}
