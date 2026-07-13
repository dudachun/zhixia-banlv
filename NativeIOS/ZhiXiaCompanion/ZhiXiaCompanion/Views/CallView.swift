import SwiftUI

struct CallView: View {
    @EnvironmentObject private var store: CompanionStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var callSession = CallSessionController()
    @State private var isLeaving = false
    let onLeave: (() -> Void)?

    init(onLeave: (() -> Void)? = nil) {
        self.onLeave = onLeave
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                callBackground
                callContent(in: geometry)
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            callSession.start(store: store)
        }
        .onDisappear {
            finishCallAfterNavigation()
        }
    }

    private func callContent(in geometry: GeometryProxy) -> some View {
        let screenWidth = min(geometry.size.width, geometry.size.height)
        let screenHeight = max(geometry.size.width, geometry.size.height)
        let layoutWidth = ZhiXiaLayout.contentWidth(for: screenWidth)
        let layoutHeight = ZhiXiaLayout.contentHeight(for: screenHeight)
        let topInset = min(max(geometry.safeAreaInsets.top, 58), 76)
        let bottomInset = max(geometry.safeAreaInsets.bottom, 24)
        let stageHeight = companionStageHeight(
            screenHeight: layoutHeight,
            topInset: topInset,
            bottomInset: bottomInset
        )

        return VStack(spacing: 0) {
            topBar
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.top, topInset + 6)

            Spacer(minLength: 6)

            companionStage(height: stageHeight, screenWidth: layoutWidth)
                .frame(maxWidth: .infinity)

            Spacer(minLength: 10)

            callStatusPanel
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)

            callControlsRow
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)

            hangupButton
                .frame(maxWidth: .infinity)
                .padding(.bottom, bottomInset + 12)
        }
        .frame(width: layoutWidth, height: layoutHeight, alignment: .top)
        .frame(width: screenWidth, height: screenHeight, alignment: .center)
    }

    private var callBackground: some View {
        LinearGradient(
            colors: [
                Color(red: 1.0, green: 0.92, blue: 0.95),
                Color(red: 0.94, green: 0.98, blue: 1.0),
                Color.white
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func companionStage(height: CGFloat, screenWidth: CGFloat) -> some View {
        let avatarSize = min(screenWidth * 0.42, 164)
        let haloSize = min(screenWidth * 0.64, avatarSize + 78)

        return VStack(spacing: 14) {
            ZStack {
                CallAuraView(
                    phase: callSession.phase,
                    amplitude: callSession.amplitude,
                    size: haloSize
                )

                CompanionCallAvatar(
                    assetName: store.currentPersona.avatarAssetName,
                    size: avatarSize,
                    phase: callSession.phase,
                    amplitude: callSession.amplitude
                )
            }
            .frame(height: max(176, height - 96))

            Text(store.currentPersona.displayName)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .foregroundStyle(.black.opacity(0.88))
                .lineLimit(1)

            TimelineView(.periodic(from: callSession.startedAt, by: 1)) { context in
                Text("正在通话 \(durationText(at: context.date))")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.5))
                    .lineLimit(1)
            }
        }
        .frame(height: height)
    }

    private var callControlsRow: some View {
        HStack(spacing: 28) {
            callControl(
                icon: callSession.isMuted ? "mic.slash.fill" : "mic.fill",
                label: callSession.isMuted ? "取消静音" : "静音",
                isActive: callSession.isMuted
            ) {
                callSession.toggleMute()
            }

            callControl(
                icon: callSession.isSpeakerOn ? "speaker.wave.2.fill" : "speaker.fill",
                label: "扬声器",
                isActive: callSession.isSpeakerOn
            ) {
                callSession.toggleSpeaker()
            }

            callControl(
                icon: callSession.phase == .speaking ? "waveform" : "ear.fill",
                label: callSession.phase == .speaking ? "说话中" : "倾听",
                isActive: callSession.phase == .speaking || callSession.phase == .listening
            ) {
            }
        }
        .frame(height: 84)
    }

    private var hangupButton: some View {
        Button {
            leaveCall()
        } label: {
            ZStack {
                Circle()
                    .fill(Color(red: 0.96, green: 0.2, blue: 0.25))
                    .frame(width: 68, height: 68)
                    .shadow(color: Color(red: 0.94, green: 0.22, blue: 0.26).opacity(0.3), radius: 14, y: 8)

                Image(systemName: "phone.down.fill")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 88, height: 88)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityLabel("挂断")
    }

    private func companionStageHeight(screenHeight: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> CGFloat {
        let reservedHeight = topInset + bottomInset + 44 + 6 + 10 + 110 + 16 + 84 + 16 + 68 + 12
        return min(330, max(260, screenHeight - reservedHeight))
    }

    private var callStatusPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: statusIcon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .frame(width: 28, height: 28)
                    .background(statusColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(store.currentPersona.displayName)在和你说")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.84))

                    Text(callSession.statusText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.black.opacity(0.48))
                        .lineLimit(1)
                }

                Spacer()

                Text("字幕")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.42))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.48), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Rectangle()
                .fill(Color.black.opacity(0.06))
                .frame(height: 0.5)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    Text(companionSpeechText)
                        .font(.system(size: 17, weight: .regular))
                        .lineSpacing(6)
                        .foregroundStyle(.black.opacity(0.78))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .id("call-subtitle-text")
                }
                .onChange(of: companionSpeechText) { _, _ in
                    withAnimation(.linear(duration: 0.08)) {
                        proxy.scrollTo("call-subtitle-text", anchor: .bottom)
                    }
                }
            }
            .frame(height: 49, alignment: .top)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(height: 110)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ZhiXiaTheme.cardBackground.opacity(0.66))
                .overlay {
                    LinearGradient(
                        colors: [
                            Color(red: 1.0, green: 0.84, blue: 0.91).opacity(0.38),
                            Color.white.opacity(0.28),
                            Color(red: 0.9, green: 0.97, blue: 1.0).opacity(0.22)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.85), lineWidth: 1)
        }
        .shadow(color: Color(red: 0.84, green: 0.36, blue: 0.52).opacity(0.16), radius: 18, y: 10)
    }

    private var companionSpeechText: String {
        let displayedText = callSession.displayedCompanionText
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !displayedText.isEmpty {
            return displayedText
        }

        if callSession.phase == .speaking {
            return " "
        }

        let text = SpeechTextSanitizer.removeStageDirections(from: callSession.lastCompanionText)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !text.isEmpty {
            return text
        }

        switch callSession.phase {
        case .speaking:
            return "我在和你说话。"
        case .thinking:
            return "等我一下，我想认真一点回答你。"
        case .recognizing:
            return "我刚刚听见你说话了，正在听清楚。"
        case .error:
            return "刚刚卡了一下，但我还在这里。"
        default:
            return "我在这里，慢慢听你说。"
        }
    }

    private var statusColor: Color {
        switch callSession.phase {
        case .idle, .recognizing, .thinking:
            Color(red: 0.95, green: 0.62, blue: 0.2)
        case .listening:
            Color(red: 0.22, green: 0.7, blue: 0.38)
        case .speaking:
            Color(red: 0.94, green: 0.28, blue: 0.49)
        case .muted, .error:
            Color(red: 0.78, green: 0.18, blue: 0.24)
        }
    }

    private var statusIcon: String {
        switch callSession.phase {
        case .idle:
            "phone.connection.fill"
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

    private var topBar: some View {
        HStack {
            Button {
                leaveCall()
            } label: {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.46))
                        .frame(width: 44, height: 44)

                    Image(systemName: "chevron.left")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.76))
                }
                .frame(width: 58, height: 58)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .accessibilityLabel("返回")

            Spacer()

            HStack(spacing: 7) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)

                Text("语音通话")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.black.opacity(0.72))
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.white.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(.white.opacity(0.7), lineWidth: 1)
            }

            Spacer()

            Color.clear
                .frame(width: 44, height: 44)
        }
        .frame(height: 44)
    }

    private func callControl(
        icon: String,
        label: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(isActive ? .white : .black.opacity(0.72))
                    .frame(width: 60, height: 60)
                    .background(
                        isActive ? Color(red: 0.94, green: 0.28, blue: 0.49) : Color.white.opacity(0.82),
                        in: Circle()
                    )
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)

                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.black.opacity(0.58))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func durationText(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(callSession.startedAt)))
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
            callSession.end()
        }
    }
}

#Preview("Call - iPhone 16", traits: .fixedLayout(width: 393, height: 852)) {
    CallView()
        .environmentObject(CompanionStore.previewConfigured)
}

private struct CompanionCallAvatar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let assetName: String
    let size: CGFloat
    let phase: CallSessionController.Phase
    let amplitude: Double

    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let slowPulse = reduceMotion ? 0 : CGFloat((sin(time * .pi * 2 / 3.2) + 1) / 2)
            let speakingPulse = reduceMotion ? 0 : CGFloat((sin(time * .pi * 2 / 0.82) + 1) / 2)
            let voicePulse = CGFloat(min(1, max(0, amplitude)))
            let activePulse = phase == .speaking ? speakingPulse : slowPulse

            Image(assetName)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay {
                    Circle()
                        .stroke(.white.opacity(0.92), lineWidth: 4)
                }
                .overlay {
                    Circle()
                        .stroke(statusColor.opacity(0.26 + Double(activePulse) * 0.22), lineWidth: 2)
                        .padding(-8 - activePulse * 5 - voicePulse * 4)
                }
                .shadow(color: statusColor.opacity(0.24), radius: 18 + activePulse * 8, y: 10)
                .scaleEffect(1 + activePulse * 0.018 + voicePulse * 0.018)
        }
        .frame(width: size + 26, height: size + 26)
        .accessibilityHidden(true)
    }

    private var statusColor: Color {
        switch phase {
        case .speaking:
            Color(red: 0.96, green: 0.32, blue: 0.56)
        case .thinking, .recognizing:
            Color(red: 0.97, green: 0.66, blue: 0.24)
        case .muted, .error:
            Color(red: 0.78, green: 0.18, blue: 0.24)
        default:
            Color(red: 0.24, green: 0.68, blue: 0.44)
        }
    }
}

private struct CallAuraView: View {
    let phase: CallSessionController.Phase
    let amplitude: Double
    let size: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let slowPulse = CGFloat((sin(time * .pi * 2 / 2.4) + 1) / 2)
            let fastPulse = CGFloat((sin(time * .pi * 2 / 0.9) + 1) / 2)
            let voicePulse = CGFloat(min(1, max(0, amplitude)))
            let activePulse = phase == .speaking ? fastPulse : slowPulse

            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.48))
                    .frame(width: size, height: size)
                    .shadow(color: auraColor.opacity(0.16), radius: 22, y: 14)

                Circle()
                    .stroke(Color.white.opacity(0.74), lineWidth: 1.1)
                    .frame(width: size + 52, height: size + 52)
                    .scaleEffect(outerScale(activePulse: activePulse, voicePulse: voicePulse))
                    .opacity(outerOpacity)

                Circle()
                    .stroke(auraColor.opacity(ringOpacity(activePulse: activePulse, voicePulse: voicePulse)), lineWidth: 3)
                    .frame(width: size + 24, height: size + 24)
                    .scaleEffect(innerScale(activePulse: activePulse, voicePulse: voicePulse))
                    .blur(radius: 0.3)

                if phase == .thinking {
                    ForEach(0..<3) { index in
                        Circle()
                            .fill(Color.white.opacity(0.72))
                            .frame(width: 6, height: 6)
                            .offset(x: CGFloat(index - 1) * 16, y: -size * 0.58)
                            .opacity(0.3 + dotOpacity(index: index, time: time) * 0.7)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var auraColor: Color {
        switch phase {
        case .speaking:
            Color(red: 0.96, green: 0.32, blue: 0.56)
        case .thinking, .recognizing:
            Color(red: 0.97, green: 0.66, blue: 0.24)
        case .muted, .error:
            Color(red: 0.78, green: 0.18, blue: 0.24)
        default:
            Color(red: 0.24, green: 0.68, blue: 0.44)
        }
    }

    private var outerOpacity: Double {
        switch phase {
        case .listening:
            0.82
        case .speaking, .thinking, .recognizing:
            0.62
        default:
            0.42
        }
    }

    private func outerScale(activePulse: CGFloat, voicePulse: CGFloat) -> CGFloat {
        switch phase {
        case .listening:
            1 + voicePulse * 0.12
        case .speaking:
            1.02 + activePulse * 0.04
        case .thinking, .recognizing:
            1 + activePulse * 0.03
        default:
            1
        }
    }

    private func innerScale(activePulse: CGFloat, voicePulse: CGFloat) -> CGFloat {
        switch phase {
        case .listening:
            0.98 + voicePulse * 0.1
        case .speaking:
            0.98 + activePulse * 0.08
        case .thinking, .recognizing:
            1 + activePulse * 0.05
        default:
            0.98
        }
    }

    private func ringOpacity(activePulse: CGFloat, voicePulse: CGFloat) -> Double {
        switch phase {
        case .listening:
            Double(0.08 + voicePulse * 0.32)
        case .speaking:
            Double(0.18 + activePulse * 0.22)
        case .thinking, .recognizing:
            Double(0.12 + activePulse * 0.14)
        default:
            0.08
        }
    }

    private func dotOpacity(index: Int, time: TimeInterval) -> Double {
        let shifted = time * 2.2 - Double(index) * 0.28
        return (sin(shifted * .pi * 2) + 1) / 2
    }
}
