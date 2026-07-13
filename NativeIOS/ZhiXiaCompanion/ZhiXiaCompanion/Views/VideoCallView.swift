import AVFoundation
import SwiftUI
import UIKit

struct VideoCallView: View {
    @EnvironmentObject private var store: CompanionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var videoSession: VideoCallSessionController
    @State private var isLeaving = false
    @State private var activeSceneID: VideoCallSceneID = .sofaDay
    let onLeave: (() -> Void)?

    @MainActor
    init(
        videoSession: VideoCallSessionController? = nil,
        onLeave: (() -> Void)? = nil
    ) {
        _videoSession = ObservedObject(wrappedValue: videoSession ?? VideoCallSessionController())
        self.onLeave = onLeave
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                videoScene(in: geometry)
                videoChrome(in: geometry)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(Color.black)
        }
        .ignoresSafeArea()
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            activeSceneID = VideoCallHourlyScenePicker.sceneIDForCurrentCall()
            videoSession.start(store: store)
        }
        .onDisappear {
            finishCallAfterNavigation()
        }
    }

    private func videoScene(in geometry: GeometryProxy) -> some View {
        let screenWidth = geometry.size.width
        let screenHeight = geometry.size.height

        return TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let sceneTime = reduceMotion ? 0 : time
            let focusBreath = reduceMotion ? 0 : videoWave(sceneTime + 1.1, period: 4.8)
            let speakingPulse = !reduceMotion && videoSession.phase == .speaking ? videoWave(sceneTime, period: 0.78) : 0
            let activeScene = VideoCallSceneCatalog.scene(for: activeSceneID)

            ZStack {
                VideoCallIllustratedScene(
                    scene: activeScene,
                    width: screenWidth,
                    height: screenHeight,
                    phase: videoSession.phase,
                    expression: videoSession.expression,
                    expressionVideoTrigger: videoSession.expressionVideoTrigger,
                    amplitude: max(videoSession.amplitude, Double(abs(speakingPulse)) * 0.48),
                    sceneTime: sceneTime,
                    reduceMotion: reduceMotion
                )

                VideoCallLensOverlay(
                    width: screenWidth,
                    height: screenHeight,
                    focus: focusBreath
                )
            }
            .frame(width: screenWidth, height: screenHeight)
            .clipped()
        }
    }

    private func videoChrome(in geometry: GeometryProxy) -> some View {
        let screenWidth = min(geometry.size.width, geometry.size.height)
        let screenHeight = max(geometry.size.width, geometry.size.height)
        let layoutWidth = ZhiXiaLayout.contentWidth(for: screenWidth)
        let layoutHeight = screenHeight
        let topInset = max(geometry.safeAreaInsets.top, 44)
        let bottomInset = max(geometry.safeAreaInsets.bottom, 18)

        return VStack(spacing: 0) {
            topBar
                .padding(.top, topInset)
                .padding(.horizontal, 14)

            Spacer(minLength: 0)

            if shouldShowTranscript {
                transcriptPanel
                    .padding(.horizontal, 18)
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            controlsRow
                .padding(.horizontal, 30)
                .padding(.bottom, bottomInset + 16)
        }
        .frame(width: layoutWidth, height: layoutHeight)
        .frame(width: screenWidth, height: screenHeight)
        .animation(.easeInOut(duration: 0.24), value: shouldShowTranscript)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                leaveCall()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(.black.opacity(0.26), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起视频电话")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)

                    Text("知夏")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }

                TimelineView(.periodic(from: videoSession.startedAt, by: 1)) { context in
                    Text("视频通话 \(durationText(at: context.date))")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }

            Spacer()

            Image(systemName: "video.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.84))
                .frame(width: 42, height: 42)
                .background(.black.opacity(0.22), in: Circle())
        }
    }

    private var transcriptPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: statusIcon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(statusColor)

                Text(videoSession.statusText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }

            if !subtitleText.isEmpty {
                Text(subtitleText)
                    .font(.system(size: 17, weight: .regular))
                    .lineSpacing(4)
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !videoSession.lastUserText.isEmpty, videoSession.phase == .thinking || videoSession.phase == .speaking {
                Text("你：\(videoSession.lastUserText)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background(.black.opacity(0.34), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 1)
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 20) {
            videoControl(
                icon: videoSession.isMuted ? "mic.slash.fill" : "mic.fill",
                label: videoSession.isMuted ? "取消静音" : "麦克风",
                isActive: !videoSession.isMuted,
                action: videoSession.toggleMute
            )

            Button {
                leaveCall()
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 66, height: 66)
                    .background(Color(red: 0.94, green: 0.18, blue: 0.22), in: Circle())
                    .shadow(color: Color(red: 0.94, green: 0.18, blue: 0.22).opacity(0.36), radius: 16, y: 8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("挂断视频电话")

            videoControl(
                icon: videoSession.isSpeakerOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                label: "扬声器",
                isActive: videoSession.isSpeakerOn,
                action: videoSession.toggleSpeaker
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        }
    }

    private func videoControl(
        icon: String,
        label: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(isActive ? .black.opacity(0.82) : .white.opacity(0.86))
                    .frame(width: 52, height: 52)
                    .background(isActive ? .white.opacity(0.9) : .white.opacity(0.18), in: Circle())

                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(width: 58)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var shouldShowTranscript: Bool {
        videoSession.phase != .listening || !videoSession.lastCompanionText.isEmpty
    }

    private var subtitleText: String {
        let displayedText = videoSession.displayedCompanionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !displayedText.isEmpty {
            return displayedText
        }

        let lastText = SpeechTextSanitizer.removeStageDirections(from: videoSession.lastCompanionText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !lastText.isEmpty {
            return lastText
        }

        switch videoSession.phase {
        case .connecting:
            return "手机放那儿就好，我马上过来。"
        case .recognizing:
            return "我听见你刚刚说话了。"
        case .thinking:
            return "等我一下，我想认真点回答你。"
        case .error:
            return "刚刚卡了一下，但视频还在。"
        default:
            return ""
        }
    }

    private var statusColor: Color {
        switch videoSession.phase {
        case .connecting, .recognizing, .thinking:
            Color(red: 1.0, green: 0.73, blue: 0.32)
        case .listening:
            Color(red: 0.42, green: 0.9, blue: 0.56)
        case .speaking:
            ZhiXiaTheme.accent
        case .muted, .error:
            Color(red: 1.0, green: 0.28, blue: 0.28)
        }
    }

    private var statusIcon: String {
        switch videoSession.phase {
        case .connecting:
            "video.fill"
        case .listening:
            "ear.fill"
        case .recognizing:
            "waveform"
        case .thinking:
            "sparkles"
        case .speaking:
            "speaker.wave.2.fill"
        case .muted:
            "mic.slash.fill"
        case .error:
            "exclamationmark.circle.fill"
        }
    }

    private func durationText(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(videoSession.startedAt)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func leaveCall() {
        guard !isLeaving else { return }
        isLeaving = true
        if let onLeave {
            onLeave()
        } else {
            dismiss()
        }

        finishCallAfterNavigation()
    }

    private func finishCallAfterNavigation() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            videoSession.end()
        }
    }

    private func videoWave(_ time: TimeInterval, period: TimeInterval) -> CGFloat {
        CGFloat(sin(time * .pi * 2 / period))
    }
}

private enum VideoCallSceneID: String, CaseIterable, Identifiable {
    case sofaDay
    case deskDay
    case bedNight
    case windowRain

    var id: String { rawValue }
}

private enum VideoCallExpressionFrame: Hashable {
    case speaking
    case blink
    case shy
    case worried
}

private struct VideoCallSceneAssetSet: Equatable {
    let id: VideoCallSceneID
    let title: String
    let assetPrefix: String
    let isReady: Bool
    let loopVideoResourceName: String?
    let shyVideoResourceName: String?
    let expressionVideoResourceNames: [String: String]
    let alignedExpressionFrames: Set<VideoCallExpressionFrame>

    init(
        id: VideoCallSceneID,
        title: String,
        assetPrefix: String,
        isReady: Bool,
        loopVideoResourceName: String? = nil,
        shyVideoResourceName: String? = nil,
        expressionVideoResourceNames: [String: String] = [:],
        alignedExpressionFrames: Set<VideoCallExpressionFrame> = [.speaking, .blink, .shy]
    ) {
        self.id = id
        self.title = title
        self.assetPrefix = assetPrefix
        self.isReady = isReady
        self.loopVideoResourceName = loopVideoResourceName
        self.shyVideoResourceName = shyVideoResourceName
        var resolvedExpressionVideoResourceNames = expressionVideoResourceNames
        if let shyVideoResourceName {
            resolvedExpressionVideoResourceNames[CompanionExpression.shy.rawValue] = shyVideoResourceName
        }
        self.expressionVideoResourceNames = resolvedExpressionVideoResourceNames
        self.alignedExpressionFrames = alignedExpressionFrames
    }

    var baseAssetName: String { "\(assetPrefix)_base" }
    var speakingAssetName: String { "\(assetPrefix)_speaking" }
    var blinkAssetName: String { "\(assetPrefix)_blink" }
    var shyAssetName: String { "\(assetPrefix)_shy" }
    var worriedAssetName: String { "\(assetPrefix)_worried" }
    var hasSpeakingFrame: Bool { alignedExpressionFrames.contains(.speaking) }
    var hasBlinkFrame: Bool { alignedExpressionFrames.contains(.blink) }
    var hasShyFrame: Bool { alignedExpressionFrames.contains(.shy) }
    var hasWorriedFrame: Bool { alignedExpressionFrames.contains(.worried) }

    func expressionVideoResourceName(for expression: CompanionExpression) -> String? {
        expressionVideoResourceNames[expression.rawValue]
    }
}

private enum VideoCallSceneCatalog {
    static let sofaDay = VideoCallSceneAssetSet(
        id: .sofaDay,
        title: "沙发日光",
        assetPrefix: "zhixia_video_sofa_live",
        isReady: true,
        loopVideoResourceName: "zhixia_video_sofa_blink_loop",
        shyVideoResourceName: "zhixia_video_sofa_shy_once",
        expressionVideoResourceNames: [
            CompanionExpression.happy.rawValue: "zhixia_video_sofa_happy_once",
            CompanionExpression.playful.rawValue: "zhixia_video_sofa_happy_once",
            CompanionExpression.worried.rawValue: "zhixia_video_sofa_worried_once",
            CompanionExpression.tearful.rawValue: "zhixia_video_sofa_worried_once",
            CompanionExpression.pout.rawValue: "zhixia_video_sofa_pout_once",
            CompanionExpression.annoyed.rawValue: "zhixia_video_sofa_pout_once",
            CompanionExpression.loving.rawValue: "zhixia_video_sofa_loving_once"
        ],
        alignedExpressionFrames: []
    )

    static let deskDay = VideoCallSceneAssetSet(
        id: .deskDay,
        title: "桌前聊天",
        assetPrefix: "zhixia_video_desk",
        isReady: false
    )

    static let bedNight = VideoCallSceneAssetSet(
        id: .bedNight,
        title: "床边夜话",
        assetPrefix: "zhixia_video_bed",
        isReady: false
    )

    static let windowRain = VideoCallSceneAssetSet(
        id: .windowRain,
        title: "窗边雨天",
        assetPrefix: "zhixia_video_window",
        isReady: false
    )

    static let plannedScenes = [
        sofaDay,
        deskDay,
        bedNight,
        windowRain
    ]

    static var readyScenes: [VideoCallSceneAssetSet] {
        plannedScenes.filter(\.isReady)
    }

    static var readySceneIDs: [VideoCallSceneID] {
        readyScenes.map(\.id)
    }

    static func scene(for id: VideoCallSceneID) -> VideoCallSceneAssetSet {
        guard let scene = plannedScenes.first(where: { $0.id == id && $0.isReady }) else {
            return sofaDay
        }

        return scene
    }
}

private enum VideoCallHourlyScenePicker {
    private static let selectedSceneIDKey = "zhixia.videoCall.hourlyScene.selectedSceneID"
    private static let selectedHourKey = "zhixia.videoCall.hourlyScene.selectedHour"

    static func sceneIDForCurrentCall(
        now: Date = Date(),
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current
    ) -> VideoCallSceneID {
        let readySceneIDs = VideoCallSceneCatalog.readySceneIDs
        guard let fallbackSceneID = readySceneIDs.first else { return .sofaDay }
        if let debugSceneID = debugForcedSceneID(), readySceneIDs.contains(debugSceneID) {
            return debugSceneID
        }

        let currentHourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        let currentHourValue = currentHourStart.timeIntervalSince1970
        let storedHourValue = defaults.double(forKey: selectedHourKey)

        if storedHourValue == currentHourValue,
           let storedRawValue = defaults.string(forKey: selectedSceneIDKey),
           let storedSceneID = VideoCallSceneID(rawValue: storedRawValue),
           readySceneIDs.contains(storedSceneID) {
            return storedSceneID
        }

        let previousSceneID = defaults.string(forKey: selectedSceneIDKey)
            .flatMap(VideoCallSceneID.init(rawValue:))
        let candidates = readySceneIDs.count > 1
            ? readySceneIDs.filter { $0 != previousSceneID }
            : readySceneIDs
        let selectedSceneID = candidates.randomElement() ?? fallbackSceneID

        defaults.set(selectedSceneID.rawValue, forKey: selectedSceneIDKey)
        defaults.set(currentHourValue, forKey: selectedHourKey)
        return selectedSceneID
    }

    private static func debugForcedSceneID(arguments: [String] = ProcessInfo.processInfo.arguments) -> VideoCallSceneID? {
        if let argument = arguments.first(where: { $0.hasPrefix("-forceVideoCallScene=") }) {
            let rawValue = String(argument.dropFirst("-forceVideoCallScene=".count))
            return VideoCallSceneID(rawValue: rawValue)
        }

        guard let flagIndex = arguments.firstIndex(of: "-forceVideoCallScene") else { return nil }
        let valueIndex = arguments.index(after: flagIndex)
        guard arguments.indices.contains(valueIndex) else { return nil }
        return VideoCallSceneID(rawValue: arguments[valueIndex])
    }
}

private struct VideoCallOneShotExpressionVideo: Equatable {
    let id: UUID
    let resourceName: String
}

private struct VideoCallIllustratedScene: View {
    private static let imageAspectRatio: CGFloat = 853.0 / 1844.0

    @State private var activeExpressionVideo: VideoCallOneShotExpressionVideo?
    @State private var lastTriggeredExpressionSignature: String?

    let scene: VideoCallSceneAssetSet
    let width: CGFloat
    let height: CGFloat
    let phase: VideoCallSessionController.Phase
    let expression: CompanionExpression
    let expressionVideoTrigger: VideoCallExpressionVideoTrigger?
    let amplitude: Double
    let sceneTime: TimeInterval
    let reduceMotion: Bool

    var body: some View {
        let breath = reduceMotion ? 0 : CGFloat(sin(sceneTime * .pi * 2 / 5.8))
        let slowDrift = reduceMotion ? 0 : CGFloat(sin((sceneTime + 1.9) * .pi * 2 / 9.7))
        let voice = CGFloat(min(1, max(0, amplitude)))
        let sceneScale = 1.02 + abs(breath) * 0.004 + voice * 0.003

        ZStack {
            ZStack {
                sceneImage(scene.baseAssetName)
                    .opacity(shouldShowLoopingBaseVideo ? 0 : baseOpacity)

                if let loopVideoResourceName = scene.loopVideoResourceName, shouldShowLoopingBaseVideo {
                    sceneLoopingVideo(loopVideoResourceName)
                        .opacity(loopingBaseVideoOpacity)
                }

                if scene.hasBlinkFrame {
                    sceneImage(scene.blinkAssetName)
                        .opacity(blinkOpacity)
                }

                if scene.hasShyFrame {
                    sceneImage(scene.shyAssetName)
                        .opacity(shouldHideLayersAboveBlink ? 0 : shyOpacity)
                }

                if scene.hasWorriedFrame {
                    sceneImage(scene.worriedAssetName)
                        .opacity(shouldHideLayersAboveBlink ? 0 : worriedOpacity)
                }

                if scene.hasSpeakingFrame {
                    sceneImage(scene.speakingAssetName)
                        .opacity(shouldHideLayersAboveBlink ? 0 : speakingOpacity)
                }

                if let activeExpressionVideo {
                    sceneOneShotVideo(activeExpressionVideo)
                        .zIndex(10)
                        .transition(.opacity)
                }
            }
            // All full-frame expression images move as one camera plate.
            .transaction { transaction in
                transaction.animation = nil
            }
            .compositingGroup()
            .scaleEffect(sceneScale)
            .offset(x: slowDrift * 1.8, y: breath * 2.4)

            VideoCallSceneAtmosphere(
                width: width,
                height: height,
                phase: phase,
                voicePulse: voice,
                sceneTime: sceneTime,
                reduceMotion: reduceMotion
            )
        }
        .frame(width: width, height: height)
        .clipped()
        .onAppear {
            triggerExpressionVideoIfNeeded()
        }
        .onChange(of: expressionVideoTrigger) { _, _ in
            triggerExpressionVideoIfNeeded()
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase != .speaking {
                resetExpressionVideo()
            }
        }
        .onChange(of: scene.id) { _, _ in
            resetExpressionVideo()
            triggerExpressionVideoIfNeeded()
        }
        .onChange(of: reduceMotion) { _, _ in
            if reduceMotion {
                resetExpressionVideo()
            } else {
                triggerExpressionVideoIfNeeded()
            }
        }
        .animation(.easeInOut(duration: 0.46), value: phase)
        .animation(.easeInOut(duration: 0.46), value: expression)
        .animation(.easeInOut(duration: 0.22), value: activeExpressionVideo)
    }

    private var baseOpacity: Double {
        hasVisibleExpressionFrame ? 0 : 1
    }

    private var loopingBaseVideoOpacity: Double {
        hasVisibleExpressionFrame ? 0 : 1
    }

    private var shouldShowLoopingBaseVideo: Bool {
        scene.loopVideoResourceName != nil && !reduceMotion
    }

    private var hasVisibleExpressionFrame: Bool {
        speakingOpacity > 0 || shyOpacity > 0 || worriedOpacity > 0 || blinkOpacity > 0
    }

    private var speakingOpacity: Double {
        guard scene.hasSpeakingFrame else { return 0 }
        guard !shouldForceShyFrame, !shouldForceWorriedFrame else { return 0 }
        guard phase == .speaking else { return 0 }
        return 1
    }

    private var shyOpacity: Double {
        guard scene.hasShyFrame else { return 0 }
        if shouldForceShyFrame { return 1 }
        guard phase != .speaking else { return 0 }
        switch expression {
        case .shy, .loving:
            return 1
        case .worried, .tearful:
            return 0
        default:
            return 0
        }
    }

    private var worriedOpacity: Double {
        guard scene.hasWorriedFrame else { return 0 }
        if shouldForceWorriedFrame { return 1 }
        guard phase != .speaking else { return 0 }
        switch expression {
        case .worried, .tearful:
            return 1
        default:
            return 0
        }
    }

    private var blinkOpacity: Double {
        guard scene.hasBlinkFrame else { return 0 }
        return shouldHideLayersAboveBlink ? 1 : 0
    }

    private var shouldHideLayersAboveBlink: Bool {
        guard scene.hasBlinkFrame else { return false }
        if ProcessInfo.processInfo.arguments.contains("-forceVideoCallBlink") {
            return true
        }

        guard !shouldForceShyFrame, !shouldForceWorriedFrame else { return false }
        guard !reduceMotion else { return false }
        let cycle = sceneTime.truncatingRemainder(dividingBy: 5.2)
        let duration = 0.18
        return isInBlinkWindow(cycle, start: 1.7, duration: duration)
            || isInBlinkWindow(cycle, start: 4.35, duration: duration)
    }

    private var shouldForceShyFrame: Bool {
        ProcessInfo.processInfo.arguments.contains("-forceVideoCallShy")
    }

    private var shouldForceWorriedFrame: Bool {
        ProcessInfo.processInfo.arguments.contains("-forceVideoCallWorried")
    }

    private func isInBlinkWindow(_ cycle: TimeInterval, start: TimeInterval, duration: TimeInterval) -> Bool {
        cycle >= start && cycle <= start + duration
    }

    private func sceneImage(_ name: String) -> some View {
        Image(name)
            .resizable()
            .interpolation(.high)
            .aspectRatio(Self.imageAspectRatio, contentMode: .fill)
            .frame(width: width, height: height)
            .clipped()
    }

    private func sceneLoopingVideo(_ resourceName: String) -> some View {
        VideoCallLoopingVideoPlate(resourceName: resourceName)
            .frame(width: width, height: height)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func sceneOneShotVideo(_ expressionVideo: VideoCallOneShotExpressionVideo) -> some View {
        VideoCallOneShotVideoPlate(
            resourceName: expressionVideo.resourceName,
            playbackID: expressionVideo.id,
            onFinish: {
                guard activeExpressionVideo?.id == expressionVideo.id else { return }
                activeExpressionVideo = nil
            }
        )
        .frame(width: width, height: height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func triggerExpressionVideoIfNeeded() {
        guard !reduceMotion else {
            resetExpressionVideo()
            return
        }
        guard phase == .speaking else {
            resetExpressionVideo()
            return
        }
        guard let expressionVideoTrigger else { return }
        guard let resourceName = scene.expressionVideoResourceName(for: expressionVideoTrigger.expression) else { return }

        let signature = "\(scene.id.rawValue):\(expressionVideoTrigger.id.uuidString):\(resourceName)"
        guard lastTriggeredExpressionSignature != signature else { return }

        lastTriggeredExpressionSignature = signature
        activeExpressionVideo = VideoCallOneShotExpressionVideo(
            id: UUID(),
            resourceName: resourceName
        )
    }

    private func resetExpressionVideo() {
        activeExpressionVideo = nil
        lastTriggeredExpressionSignature = nil
    }
}

private struct VideoCallLoopingVideoPlate: UIViewRepresentable {
    let resourceName: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.backgroundColor = UIColor.clear.cgColor
        context.coordinator.configure(resourceName: resourceName, in: view)
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        context.coordinator.configure(resourceName: resourceName, in: uiView)
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.stop()
        uiView.playerLayer.player = nil
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }

    final class Coordinator {
        private var configuredResourceName: String?
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?

        func configure(resourceName: String, in view: PlayerContainerView) {
            guard configuredResourceName != resourceName else {
                player?.play()
                return
            }

            stop()
            configuredResourceName = resourceName

            guard let url = Bundle.main.url(forResource: resourceName, withExtension: "mp4") else {
                #if DEBUG
                print("VideoCallLoopingVideoPlate missing resource: \(resourceName).mp4")
                #endif
                return
            }

            let queuePlayer = AVQueuePlayer()
            queuePlayer.isMuted = true
            queuePlayer.actionAtItemEnd = .none
            looper = AVPlayerLooper(player: queuePlayer, templateItem: AVPlayerItem(url: url))
            player = queuePlayer
            view.playerLayer.player = queuePlayer
            queuePlayer.play()
        }

        func stop() {
            player?.pause()
            player?.removeAllItems()
            player = nil
            looper = nil
            configuredResourceName = nil
        }
    }
}

private struct VideoCallOneShotVideoPlate: UIViewRepresentable {
    let resourceName: String
    let playbackID: UUID
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.backgroundColor = UIColor.clear.cgColor
        context.coordinator.onFinish = onFinish
        context.coordinator.configure(
            resourceName: resourceName,
            playbackID: playbackID,
            in: view
        )
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        context.coordinator.onFinish = onFinish
        context.coordinator.configure(
            resourceName: resourceName,
            playbackID: playbackID,
            in: uiView
        )
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.stop()
        uiView.playerLayer.player = nil
    }

    final class PlayerContainerView: UIView {
        override static var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }

    final class Coordinator {
        var onFinish: () -> Void
        private var configuredResourceName: String?
        private var configuredPlaybackID: UUID?
        private var player: AVPlayer?
        private var endObserver: NSObjectProtocol?
        private var hasFinished = false

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func configure(resourceName: String, playbackID: UUID, in view: PlayerContainerView) {
            guard configuredResourceName != resourceName || configuredPlaybackID != playbackID else {
                player?.play()
                return
            }

            stop()
            configuredResourceName = resourceName
            configuredPlaybackID = playbackID

            guard let url = Bundle.main.url(forResource: resourceName, withExtension: "mp4") else {
                #if DEBUG
                print("VideoCallOneShotVideoPlate missing resource: \(resourceName).mp4")
                #endif
                return
            }

            let playerItem = AVPlayerItem(url: url)
            let player = AVPlayer(playerItem: playerItem)
            player.isMuted = true
            player.actionAtItemEnd = .pause
            self.player = player
            view.playerLayer.player = player
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: playerItem,
                queue: .main
            ) { [weak self] _ in
                self?.finish()
            }
            player.play()
        }

        func stop() {
            player?.pause()
            player = nil
            configuredResourceName = nil
            configuredPlaybackID = nil
            hasFinished = false
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
        }

        private func finish() {
            guard !hasFinished else { return }
            hasFinished = true
            player?.pause()
            onFinish()
        }

        deinit {
            stop()
        }
    }
}

private struct VideoCallSceneAtmosphere: View {
    let width: CGFloat
    let height: CGFloat
    let phase: VideoCallSessionController.Phase
    let voicePulse: CGFloat
    let sceneTime: TimeInterval
    let reduceMotion: Bool

    var body: some View {
        let lightBreath = reduceMotion ? 0 : CGFloat(sin((sceneTime + 0.6) * .pi * 2 / 7.4))

        ZStack {
            LinearGradient(
                colors: [
                    .black.opacity(0.05),
                    .clear,
                    .black.opacity(0.42)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            RadialGradient(
                colors: [
                    Color.white.opacity(0.16 + Double(max(0, lightBreath)) * 0.04),
                    .clear
                ],
                center: .topLeading,
                startRadius: 12,
                endRadius: width * 0.96
            )
            .blendMode(.screen)

            if phase == .speaking {
                Circle()
                    .stroke(ZhiXiaTheme.accent.opacity(0.08 + Double(voicePulse) * 0.06), lineWidth: 1.5)
                    .frame(width: width * (0.74 + voicePulse * 0.04), height: width * (0.74 + voicePulse * 0.04))
                    .blur(radius: 18)
                    .offset(y: -height * 0.13)
            }

            Rectangle()
                .fill(.black.opacity(0.1))
                .frame(height: height * 0.23)
                .blur(radius: 28)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
    }
}

private struct VideoCallCharacterStage: View {
    let width: CGFloat
    let height: CGFloat
    let phase: CallSessionController.Phase
    let expression: CompanionExpression
    let isSpeaking: Bool
    let amplitude: Double
    let sceneTime: TimeInterval
    let reduceMotion: Bool

    var body: some View {
        let portraitWidth = min(width * 0.78, 318)
        let portraitHeight = portraitWidth * 1.18
        let topOffset = height * 0.14
        let pose = poseTransform

        return ZStack {
            Ellipse()
                .fill(.black.opacity(0.14))
                .frame(width: portraitWidth * 0.74, height: 28)
                .blur(radius: 11)
                .offset(x: pose.shadowOffset.width, y: portraitHeight * 0.51 + pose.shadowOffset.height)

            VideoCallSeatedDepthHalo(width: portraitWidth, height: portraitHeight)
                .offset(x: pose.offset.width * 0.4, y: pose.offset.height * 0.22)

            AnimatedZhiXiaPortrait(
                width: portraitWidth,
                height: portraitHeight,
                assetName: CompanionPersona.zhixia.halfbodyAssetName,
                phase: phase,
                expression: expression,
                isSpeaking: isSpeaking,
                amplitude: amplitude
            )
            .scaleEffect(pose.scale)
            .rotationEffect(.degrees(pose.rotation))
            .offset(pose.offset)
            .shadow(color: .black.opacity(0.22), radius: 18, y: 12)
        }
        .frame(width: width, height: height, alignment: .top)
        .offset(y: topOffset)
        .animation(.easeInOut(duration: 0.28), value: phase)
        .animation(.easeInOut(duration: 0.28), value: expression)
    }

    private struct PoseTransform {
        let scale: CGFloat
        let rotation: Double
        let offset: CGSize
        let shadowOffset: CGSize
    }

    private var poseTransform: PoseTransform {
        guard !reduceMotion else {
            return PoseTransform(scale: 1, rotation: 0, offset: .zero, shadowOffset: .zero)
        }

        let slowDrift = CGFloat(sin(sceneTime * .pi * 2 / 7.8))
        let nearDrift = CGFloat(sin((sceneTime + 1.7) * .pi * 2 / 4.9))
        let voice = CGFloat(min(1, max(0, amplitude)))

        switch phase {
        case .listening:
            return PoseTransform(
                scale: 1.002 + voice * 0.006,
                rotation: Double(slowDrift * 0.25),
                offset: CGSize(width: slowDrift * 1.8, height: -2 + nearDrift * 0.9 + voice * 1.4),
                shadowOffset: CGSize(width: slowDrift * 1.2, height: 0)
            )
        case .recognizing, .thinking:
            return PoseTransform(
                scale: 1.012,
                rotation: Double(-0.24 + slowDrift * 0.16),
                offset: CGSize(width: -3 + slowDrift * 1.1, height: -5 + nearDrift * 0.8),
                shadowOffset: CGSize(width: -2, height: -1)
            )
        case .speaking:
            return PoseTransform(
                scale: 1.024 + voice * 0.006,
                rotation: Double(nearDrift * 0.26),
                offset: CGSize(width: nearDrift * 2.1, height: -8 + slowDrift * 1.2),
                shadowOffset: CGSize(width: nearDrift * 1.8, height: -2)
            )
        case .muted:
            return PoseTransform(
                scale: 0.988,
                rotation: Double(slowDrift * 0.18),
                offset: CGSize(width: slowDrift, height: 3),
                shadowOffset: .zero
            )
        case .error:
            return PoseTransform(
                scale: 1.002,
                rotation: -0.35,
                offset: CGSize(width: -2, height: -2),
                shadowOffset: CGSize(width: -1, height: 0)
            )
        default:
            return PoseTransform(
                scale: 0.998,
                rotation: Double(slowDrift * 0.16),
                offset: CGSize(width: slowDrift * 1.2, height: nearDrift * 0.7),
                shadowOffset: CGSize(width: slowDrift, height: 0)
            )
        }
    }
}

private struct VideoCallSeatedDepthHalo: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack {
            Ellipse()
                .fill(Color.white.opacity(0.12))
                .frame(width: width * 0.74, height: height * 0.22)
                .blur(radius: 28)
                .offset(y: -height * 0.06)

            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 0.4, green: 0.27, blue: 0.24).opacity(0.13))
                .frame(width: width * 1.0, height: height * 0.38)
                .blur(radius: 18)
                .offset(y: height * 0.29)
        }
        .allowsHitTesting(false)
    }
}

private struct VideoCallFluidLightLayer: View {
    let time: TimeInterval
    let voicePulse: CGFloat
    let isSpeaking: Bool
    let reduceMotion: Bool

    var body: some View {
        let primaryPhase = reduceMotion ? 0 : CGFloat(sin(time * .pi * 2 / 9.2))
        let secondaryPhase = reduceMotion ? 0 : CGFloat(sin((time + 2.1) * .pi * 2 / 11.6))
        let response = isSpeaking ? min(0.16, voicePulse * 0.16) : 0

        ZStack {
            FluidLightRibbon(
                phase: primaryPhase,
                verticalPosition: 0.28,
                thickness: 0.24
            )
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.0),
                        Color(red: 1.0, green: 0.78, blue: 0.88).opacity(0.28 + Double(response)),
                        Color(red: 0.72, green: 0.9, blue: 1.0).opacity(0.18),
                        Color.white.opacity(0.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .blur(radius: 18)
            .offset(x: primaryPhase * 12, y: secondaryPhase * 8)

            FluidLightRibbon(
                phase: secondaryPhase,
                verticalPosition: 0.58,
                thickness: 0.2
            )
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.0),
                        ZhiXiaTheme.accent.opacity(0.12 + Double(response) * 0.8),
                        Color(red: 1.0, green: 0.86, blue: 0.54).opacity(0.13),
                        Color.white.opacity(0.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .blur(radius: 22)
            .offset(x: -secondaryPhase * 16, y: primaryPhase * 10)
        }
        .blendMode(.screen)
        .opacity(0.92)
        .allowsHitTesting(false)
    }
}

private struct FluidLightRibbon: Shape {
    let phase: CGFloat
    let verticalPosition: CGFloat
    let thickness: CGFloat

    var animatableData: CGFloat {
        get { phase }
        set { }
    }

    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        let top = height * (verticalPosition - thickness * 0.5 + phase * 0.025)
        let bottom = height * (verticalPosition + thickness * 0.5 - phase * 0.018)
        let left = -width * 0.18
        let right = width * 1.18
        let lift = height * phase * 0.055
        let bend = height * (0.09 + abs(phase) * 0.035)

        var path = Path()
        path.move(to: CGPoint(x: left, y: top))
        path.addCurve(
            to: CGPoint(x: right, y: top + lift),
            control1: CGPoint(x: width * 0.18, y: top - bend),
            control2: CGPoint(x: width * 0.72, y: top + bend + lift)
        )
        path.addLine(to: CGPoint(x: right, y: bottom + lift))
        path.addCurve(
            to: CGPoint(x: left, y: bottom),
            control1: CGPoint(x: width * 0.72, y: bottom - bend + lift),
            control2: CGPoint(x: width * 0.18, y: bottom + bend)
        )
        path.closeSubpath()
        return path
    }
}

private struct VideoCallRoomBackdrop: View {
    let time: TimeInterval
    let exposure: CGFloat
    let voicePulse: CGFloat
    let isSpeaking: Bool
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.98, green: 0.78, blue: 0.84),
                    Color(red: 0.82, green: 0.9, blue: 0.96),
                    Color(red: 0.62, green: 0.52, blue: 0.72)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VideoCallFluidLightLayer(
                time: time,
                voicePulse: voicePulse,
                isSpeaking: isSpeaking,
                reduceMotion: reduceMotion
            )

            VideoCallRemoteRoomDepthLayer(
                time: time,
                exposure: exposure,
                reduceMotion: reduceMotion
            )

            windowLayer
                .offset(x: -72, y: -170)
                .opacity(0.9 + Double(exposure) * 0.04)

            curtainLayer
                .offset(x: -8, y: -130)

            wallShelfLayer
                .offset(x: 112, y: -76)
                .opacity(0.74)

            Circle()
                .fill(Color.white.opacity(0.26 + Double(max(0, exposure)) * 0.06))
                .frame(width: 310, height: 310)
                .blur(radius: 42)
                .offset(x: -96, y: -138)

            Circle()
                .fill(ZhiXiaTheme.accent.opacity(isSpeaking ? 0.16 + Double(voicePulse) * 0.08 : 0.08))
                .frame(width: 250, height: 250)
                .blur(radius: 54)
                .offset(x: 112, y: 28)
        }
    }

    private var windowLayer: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.white.opacity(0.4))
                .frame(width: 164, height: 224)
                .overlay {
                    VStack(spacing: 0) {
                        Color.white.opacity(0.42)
                        Color(red: 0.74, green: 0.9, blue: 1.0).opacity(0.22)
                    }
                }
                .overlay {
                    HStack(spacing: 0) {
                        Rectangle().fill(.white.opacity(0.38)).frame(width: 4)
                        Spacer()
                        Rectangle().fill(.white.opacity(0.38)).frame(width: 4)
                    }
                    .padding(.horizontal, 78)
                }

            ForEach(0..<5) { index in
                Capsule()
                    .fill(Color(red: 0.42, green: 0.66, blue: 0.48).opacity(0.22))
                    .frame(width: 14, height: 52 + CGFloat(index % 2) * 18)
                    .rotationEffect(.degrees(Double(index) * 7 - 12))
                    .offset(x: CGFloat(index) * 22 - 52, y: 72 + CGFloat(index % 2) * 9)
            }
        }
    }

    private var curtainLayer: some View {
        HStack(spacing: 6) {
            ForEach(0..<5) { index in
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(red: 1.0, green: 0.58, blue: 0.68).opacity(0.28))
                    .frame(width: 18, height: 250)
                    .scaleEffect(x: 0.8 + CGFloat(index % 2) * 0.24, anchor: .top)
            }
        }
        .blur(radius: 0.4)
        .opacity(0.86)
    }

    private var wallShelfLayer: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(0..<3) { row in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(red: 0.52, green: 0.34, blue: 0.24).opacity(0.28))
                        .frame(width: 110, height: 9)

                    Circle()
                        .fill(Color(red: 0.46, green: 0.68, blue: 0.45).opacity(0.34))
                        .frame(width: 24 + CGFloat(row) * 4, height: 24 + CGFloat(row) * 4)
                }
            }
        }
        .blur(radius: 0.3)
    }
}

private struct VideoCallRemoteRoomDepthLayer: View {
    let time: TimeInterval
    let exposure: CGFloat
    let reduceMotion: Bool

    var body: some View {
        let drift = reduceMotion ? 0 : CGFloat(sin((time + 0.7) * .pi * 2 / 10.4))
        let lampGlow = 0.18 + Double(max(0, exposure)) * 0.04

        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.12))
                .frame(width: 260, height: 124)
                .blur(radius: 16)
                .offset(x: -28 + drift * 3, y: 150)

            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 0.72, green: 0.5, blue: 0.52).opacity(0.24))
                .frame(width: 270, height: 72)
                .offset(x: -8 + drift * 2, y: 196)
                .blur(radius: 2.4)

            HStack(spacing: 42) {
                ForEach(0..<3) { index in
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(red: 0.46, green: 0.28, blue: 0.24).opacity(0.16))
                        .frame(width: 48, height: 8)
                        .offset(y: CGFloat(index % 2) * 8)
                }
            }
            .offset(x: -6, y: 176)
            .blur(radius: 1.2)

            lampLayer(glow: lampGlow)
                .offset(x: 132 - drift * 1.6, y: 34)

            VStack(spacing: 18) {
                ForEach(0..<4) { index in
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                        .frame(width: 72 + CGFloat(index % 2) * 20, height: 2)
                }
            }
            .offset(x: 130, y: -180)
            .blur(radius: 0.5)
        }
        .allowsHitTesting(false)
    }

    private func lampLayer(glow: Double) -> some View {
        ZStack {
            Circle()
                .fill(Color(red: 1.0, green: 0.82, blue: 0.56).opacity(glow))
                .frame(width: 130, height: 130)
                .blur(radius: 28)

            Path { path in
                path.move(to: CGPoint(x: 0, y: -36))
                path.addLine(to: CGPoint(x: 25, y: 12))
                path.addLine(to: CGPoint(x: -25, y: 12))
                path.closeSubpath()
            }
            .fill(Color(red: 1.0, green: 0.82, blue: 0.66).opacity(0.26))
            .frame(width: 58, height: 58)
            .blur(radius: 0.5)

            Capsule()
                .fill(Color(red: 0.44, green: 0.29, blue: 0.24).opacity(0.24))
                .frame(width: 4, height: 72)
                .offset(y: 52)
        }
    }
}

private struct VideoCallTableForeground: View {
    let width: CGFloat
    let height: CGFloat
    let pulse: CGFloat
    let reduceMotion: Bool

    var body: some View {
        VStack {
            Spacer()

            ZStack(alignment: .top) {
                DeskPlaneShape()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.32, green: 0.2, blue: 0.2).opacity(0.82),
                                Color(red: 0.62, green: 0.37, blue: 0.38).opacity(0.74),
                                Color(red: 0.24, green: 0.16, blue: 0.18).opacity(0.92)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: width * 1.25, height: height * 0.26)
                    .offset(y: 58 + (reduceMotion ? 0 : pulse * 1.4))
                    .blur(radius: 0.35)

                Capsule()
                    .fill(.white.opacity(0.1))
                    .frame(width: width * 0.66, height: 3)
                    .blur(radius: 0.4)
                    .offset(y: 69)

                Ellipse()
                    .fill(.black.opacity(0.28))
                    .frame(width: width * 0.72, height: 30)
                    .blur(radius: 14)
                    .offset(y: 90)

                HStack {
                    blurredDeskItem(color: Color(red: 1.0, green: 0.74, blue: 0.82), width: 56, height: 32)
                        .offset(x: -24, y: 94)

                    Spacer()

                    blurredDeskItem(color: Color(red: 0.7, green: 0.88, blue: 0.76), width: 48, height: 42)
                        .offset(x: 26, y: 86)
                }
                .frame(width: width * 1.02)

                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.black.opacity(0.18))
                    .frame(width: width * 0.46, height: 9)
                    .blur(radius: 5)
                    .offset(y: 112)
            }
            .frame(height: height * 0.24)
        }
        .allowsHitTesting(false)
    }

    private func blurredDeskItem(color: Color, width itemWidth: CGFloat, height itemHeight: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(color.opacity(0.16))
            .frame(width: itemWidth, height: itemHeight)
            .blur(radius: 7)
    }
}

private struct DeskPlaneShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.08, y: rect.minY + rect.height * 0.06))
        path.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.08, y: rect.minY + rect.height * 0.06))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private struct VideoCallLensOverlay: View {
    let width: CGFloat
    let height: CGFloat
    let focus: CGFloat

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    .black.opacity(0.24),
                    .clear,
                    .black.opacity(0.34)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.white.opacity(0.12 + Double(abs(focus)) * 0.04), lineWidth: 1)
                .padding(.horizontal, 7)
                .padding(.vertical, 7)

            VStack {
                HStack {
                    cornerMark
                    Spacer()
                    cornerMark.rotationEffect(.degrees(90))
                }

                Spacer()

                HStack {
                    cornerMark.rotationEffect(.degrees(-90))
                    Spacer()
                    cornerMark.rotationEffect(.degrees(180))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 72)
            .opacity(0.36)
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
    }

    private var cornerMark: some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 26))
            path.addLine(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 26, y: 0))
        }
        .stroke(.white.opacity(0.62), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        .frame(width: 26, height: 26)
    }
}

#Preview("Video Call - iPhone 16", traits: .fixedLayout(width: 393, height: 852)) {
    VideoCallView()
        .environmentObject(CompanionStore.previewConfigured)
}
