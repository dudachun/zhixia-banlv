import SwiftUI

struct AnimatedZhiXiaPortrait: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let width: CGFloat
    let height: CGFloat
    let assetName: String
    let phase: CallSessionController.Phase
    let expression: CompanionExpression
    let isSpeaking: Bool
    let amplitude: Double

    init(
        width: CGFloat,
        height: CGFloat,
        assetName: String = CompanionPersona.zhixia.halfbodyAssetName,
        phase: CallSessionController.Phase,
        expression: CompanionExpression,
        isSpeaking: Bool,
        amplitude: Double
    ) {
        self.width = width
        self.height = height
        self.assetName = assetName
        self.phase = phase
        self.expression = expression
        self.isSpeaking = isSpeaking
        self.amplitude = amplitude
    }

    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let breath = reduceMotion ? 0 : wave(time, period: 3.6)
            let sway = reduceMotion ? 0 : wave(time + 0.8, period: 5.4)
            let hair = reduceMotion ? 0 : wave(time + 0.35, period: 2.7)
            let speakPulse = !reduceMotion && isSpeaking ? wave(time, period: 0.68) : 0
            let thinkingPulse = !reduceMotion && phase == .thinking ? wave(time, period: 1.4) : 0
            let listeningPulse = !reduceMotion && (phase == .listening || phase == .recognizing) ? CGFloat(amplitude) : 0
            let expressionPulse = reduceMotion ? 0 : wave(time + 0.2, period: expressionPulsePeriod)
            let audioPulse = CGFloat(min(0.018, max(0, amplitude) * 0.018))
            let blink = reduceMotion ? 0 : blinkProgress(at: time)

            ZStack {
                hairFlutterLayer(hair: hair)

                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width, height: height)

                expressionLayer(expression: visibleExpression, pulse: expressionPulse)
                blinkLayer(progress: blink)

                if isSpeaking {
                    speakingMouthLayer(pulse: speakPulse, amplitude: CGFloat(amplitude))
                }

                if shouldShowCheeks {
                    cheekHighlights(pulse: max(speakPulse, expressionPulse), intensity: cheekIntensity)
                }

                if phase == .thinking {
                    thinkingGlow(pulse: thinkingPulse)
                }
            }
            .frame(width: width, height: height)
            .scaleEffect(1 + breath * 0.008 + audioPulse + listeningPulse * 0.006)
            .rotationEffect(.degrees(sway * 0.45 + listeningPulse * 0.16))
            .offset(x: sway * 1.4, y: breath * 1.1 - listeningPulse * 0.8)
            .animation(.easeInOut(duration: 0.28), value: phase)
            .animation(.easeInOut(duration: 0.32), value: expression)
        }
    }

    private func hairFlutterLayer(hair: CGFloat) -> some View {
        Image(assetName)
            .resizable()
            .scaledToFit()
            .frame(width: width, height: height)
            .mask(ZhiXiaHairMotionMask())
            .scaleEffect(x: 1 + hair * 0.006, y: 1, anchor: .top)
            .rotationEffect(.degrees(hair * 0.36), anchor: .top)
            .offset(x: hair * 2.2, y: -abs(hair) * 0.5)
            .opacity(0.34)
            .blur(radius: 0.25)
            .allowsHitTesting(false)
    }

    private var visibleExpression: CompanionExpression {
        switch phase {
        case .thinking:
            return .thinking
        case .listening, .recognizing:
            return expression == .neutral ? .listening : expression
        case .error:
            return .worried
        default:
            return expression
        }
    }

    private var expressionPulsePeriod: TimeInterval {
        switch visibleExpression {
        case .happy, .playful:
            1.6
        case .shy, .pout, .annoyed:
            2.0
        case .worried, .tearful:
            2.8
        default:
            2.3
        }
    }

    private var shouldShowCheeks: Bool {
        isSpeaking || [.softSmile, .happy, .shy, .playful, .loving, .pout].contains(visibleExpression)
    }

    private var cheekIntensity: Double {
        switch visibleExpression {
        case .shy:
            1.0
        case .happy, .playful, .loving:
            0.74
        case .pout:
            0.64
        default:
            0.42
        }
    }

    private func cheekHighlights(pulse: CGFloat, intensity: Double) -> some View {
        let baseOpacity = 0.08 + intensity * 0.15
        return ZStack {
            Ellipse()
                .fill(Color(red: 1, green: 0.42, blue: 0.56).opacity(baseOpacity + Double(0.05 * pulse)))
                .frame(width: width * (0.082 + CGFloat(intensity) * 0.018), height: height * 0.025)
                .position(x: width * 0.44, y: height * 0.31)

            Ellipse()
                .fill(Color(red: 1, green: 0.42, blue: 0.56).opacity(baseOpacity * 0.9 + Double(0.04 * pulse)))
                .frame(width: width * (0.078 + CGFloat(intensity) * 0.016), height: height * 0.024)
                .position(x: width * 0.59, y: height * 0.31)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func expressionLayer(expression: CompanionExpression, pulse: CGFloat) -> some View {
        switch expression {
        case .neutral:
            EmptyView()
        case .listening:
            listeningLayer(pulse: pulse)
        case .thinking:
            thinkingFaceLayer(pulse: pulse)
        case .softSmile:
            smileLayer(pulse: pulse, warmth: 0.42)
        case .happy:
            happyLayer(pulse: pulse)
        case .shy:
            shyLayer(pulse: pulse)
        case .worried:
            worriedLayer(pulse: pulse, tearful: false)
        case .tearful:
            worriedLayer(pulse: pulse, tearful: true)
        case .pout:
            poutLayer(pulse: pulse)
        case .annoyed:
            annoyedLayer(pulse: pulse)
        case .playful:
            playfulLayer(pulse: pulse)
        case .loving:
            lovingLayer(pulse: pulse)
        }
    }

    private func listeningLayer(pulse: CGFloat) -> some View {
        eyeGlow(color: Color(red: 0.38, green: 0.72, blue: 0.92), opacity: 0.05 + Double(abs(pulse)) * 0.04)
            .allowsHitTesting(false)
    }

    private func thinkingFaceLayer(pulse: CGFloat) -> some View {
        ZStack {
            eyeGlow(color: Color(red: 0.96, green: 0.64, blue: 0.26), opacity: 0.05 + Double(abs(pulse)) * 0.03)
            browPair(kind: .softConcern, opacity: 0.18)
        }
        .allowsHitTesting(false)
    }

    private func smileLayer(pulse: CGFloat, warmth: Double) -> some View {
        ZStack {
            eyeGlow(color: Color(red: 1.0, green: 0.62, blue: 0.74), opacity: warmth * 0.12)
            mouthCurve(smile: 0.62, opacity: 0.14 + warmth * 0.08)
                .scaleEffect(1 + pulse * 0.015)
        }
        .allowsHitTesting(false)
    }

    private func happyLayer(pulse: CGFloat) -> some View {
        ZStack {
            smileLayer(pulse: pulse, warmth: 0.78)
            sparkle(x: width * 0.36, y: height * 0.23, pulse: pulse, size: 6)
            sparkle(x: width * 0.64, y: height * 0.25, pulse: -pulse, size: 5)
        }
        .allowsHitTesting(false)
    }

    private func shyLayer(pulse: CGFloat) -> some View {
        ZStack {
            eyeGlow(color: Color(red: 1.0, green: 0.48, blue: 0.62), opacity: 0.14 + Double(abs(pulse)) * 0.04)
            browPair(kind: .shy, opacity: 0.16)
            mouthCurve(smile: 0.36, opacity: 0.16)
                .offset(y: height * 0.004)
        }
        .allowsHitTesting(false)
    }

    private func worriedLayer(pulse: CGFloat, tearful: Bool) -> some View {
        ZStack {
            eyeGlow(color: Color(red: 0.45, green: 0.62, blue: 0.9), opacity: tearful ? 0.16 : 0.1)
            browPair(kind: .softConcern, opacity: tearful ? 0.27 : 0.2)
            mouthCurve(smile: -0.32, opacity: 0.12)
                .offset(y: height * 0.006)

            if tearful {
                tearDrop(x: width * 0.59, y: height * 0.303, pulse: pulse)
            }
        }
        .allowsHitTesting(false)
    }

    private func poutLayer(pulse: CGFloat) -> some View {
        ZStack {
            cheekPuffs(pulse: pulse)
            browPair(kind: .pout, opacity: 0.22)
            Circle()
                .stroke(Color.black.opacity(0.12), lineWidth: 1.2)
                .frame(width: width * 0.024, height: width * 0.017)
                .position(x: width * 0.515, y: height * 0.356)
        }
        .allowsHitTesting(false)
    }

    private func annoyedLayer(pulse: CGFloat) -> some View {
        ZStack {
            browPair(kind: .annoyed, opacity: 0.29)
            cheekPuffs(pulse: pulse)
                .opacity(0.72)
            mouthCurve(smile: -0.22, opacity: 0.15)
                .offset(y: height * 0.004)
        }
        .allowsHitTesting(false)
    }

    private func playfulLayer(pulse: CGFloat) -> some View {
        ZStack {
            smileLayer(pulse: pulse, warmth: 0.84)
            browPair(kind: .playful, opacity: 0.18)
            sparkle(x: width * 0.63, y: height * 0.235, pulse: pulse, size: 7)
        }
        .allowsHitTesting(false)
    }

    private func lovingLayer(pulse: CGFloat) -> some View {
        ZStack {
            smileLayer(pulse: pulse, warmth: 0.92)
            eyeGlow(color: Color(red: 1.0, green: 0.38, blue: 0.58), opacity: 0.13 + Double(abs(pulse)) * 0.03)
        }
        .allowsHitTesting(false)
    }

    private func eyeGlow(color: Color, opacity: Double) -> some View {
        ZStack {
            Ellipse()
                .fill(color.opacity(opacity))
                .frame(width: width * 0.1, height: height * 0.035)
                .position(x: width * 0.435, y: height * 0.272)

            Ellipse()
                .fill(color.opacity(opacity * 0.92))
                .frame(width: width * 0.096, height: height * 0.034)
                .position(x: width * 0.585, y: height * 0.274)
        }
    }

    private enum BrowKind {
        case shy
        case softConcern
        case pout
        case annoyed
        case playful
    }

    private func browPair(kind: BrowKind, opacity: Double) -> some View {
        let leftRotation: Double
        let rightRotation: Double
        let yOffset: CGFloat
        let leftX: CGFloat
        let rightX: CGFloat

        switch kind {
        case .shy:
            leftRotation = -8
            rightRotation = 8
            yOffset = 0
            leftX = 0.43
            rightX = 0.59
        case .softConcern:
            leftRotation = 12
            rightRotation = -12
            yOffset = -height * 0.004
            leftX = 0.43
            rightX = 0.59
        case .pout:
            leftRotation = 10
            rightRotation = -10
            yOffset = -height * 0.008
            leftX = 0.43
            rightX = 0.59
        case .annoyed:
            leftRotation = 16
            rightRotation = -16
            yOffset = -height * 0.01
            leftX = 0.43
            rightX = 0.59
        case .playful:
            leftRotation = -3
            rightRotation = -12
            yOffset = -height * 0.006
            leftX = 0.43
            rightX = 0.59
        }

        return ZStack {
            Capsule()
                .fill(Color(red: 0.22, green: 0.13, blue: 0.1).opacity(opacity))
                .frame(width: width * 0.067, height: 2)
                .rotationEffect(.degrees(leftRotation))
                .position(x: width * leftX, y: height * 0.239 + yOffset)

            Capsule()
                .fill(Color(red: 0.22, green: 0.13, blue: 0.1).opacity(opacity))
                .frame(width: width * 0.067, height: 2)
                .rotationEffect(.degrees(rightRotation))
                .position(x: width * rightX, y: height * 0.239 + yOffset)
        }
    }

    private func mouthCurve(smile: CGFloat, opacity: Double) -> some View {
        ZhiXiaMouthCurve(smile: smile)
            .stroke(Color(red: 0.42, green: 0.15, blue: 0.15).opacity(opacity), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: width * 0.07, height: height * 0.024)
            .position(x: width * 0.514, y: height * 0.357)
    }

    private func cheekPuffs(pulse: CGFloat) -> some View {
        ZStack {
            Ellipse()
                .fill(Color(red: 1.0, green: 0.6, blue: 0.68).opacity(0.11 + Double(abs(pulse)) * 0.03))
                .frame(width: width * 0.095, height: height * 0.031)
                .position(x: width * 0.43, y: height * 0.316)

            Ellipse()
                .fill(Color(red: 1.0, green: 0.6, blue: 0.68).opacity(0.1 + Double(abs(pulse)) * 0.03))
                .frame(width: width * 0.09, height: height * 0.03)
                .position(x: width * 0.6, y: height * 0.316)
        }
    }

    private func tearDrop(x: CGFloat, y: CGFloat, pulse: CGFloat) -> some View {
        Capsule()
            .fill(Color(red: 0.58, green: 0.78, blue: 1.0).opacity(0.42 + Double(abs(pulse)) * 0.1))
            .frame(width: 4, height: 9)
            .rotationEffect(.degrees(12))
            .position(x: x, y: y + abs(pulse) * 2)
    }

    private func sparkle(x: CGFloat, y: CGFloat, pulse: CGFloat, size: CGFloat) -> some View {
        ZStack {
            Capsule()
                .fill(Color.white.opacity(0.62 + Double(abs(pulse)) * 0.12))
                .frame(width: size * 0.36, height: size)

            Capsule()
                .fill(Color.white.opacity(0.62 + Double(abs(pulse)) * 0.12))
                .frame(width: size, height: size * 0.36)
        }
        .rotationEffect(.degrees(45 + pulse * 8))
        .position(x: x, y: y)
    }

    private func thinkingGlow(pulse: CGFloat) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color.white.opacity(0.22 + pulse * 0.04),
                        Color(red: 1.0, green: 0.72, blue: 0.84).opacity(0.08),
                        Color.clear
                    ],
                    center: .center,
                    startRadius: width * 0.12,
                    endRadius: width * 0.56
                )
            )
            .frame(width: width * 1.1, height: width * 1.1)
            .offset(y: -height * 0.08)
            .allowsHitTesting(false)
    }

    private func blinkLayer(progress: CGFloat) -> some View {
        let clamped = min(1, max(0, progress))
        return ZStack {
            eyelid(x: width * 0.435, y: height * 0.272, progress: clamped)
            eyelid(x: width * 0.585, y: height * 0.274, progress: clamped * 0.96)
        }
        .opacity(clamped > 0 ? 1 : 0)
        .allowsHitTesting(false)
    }

    private func eyelid(x: CGFloat, y: CGFloat, progress: CGFloat) -> some View {
        Capsule()
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.98, green: 0.72, blue: 0.67).opacity(0.42),
                        Color(red: 0.34, green: 0.19, blue: 0.14).opacity(0.18)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: width * 0.086, height: max(1.2, height * 0.026 * progress))
            .position(x: x, y: y - height * 0.002)
            .blur(radius: 0.15)
    }

    private func speakingMouthLayer(pulse: CGFloat, amplitude: CGFloat) -> some View {
        let openAmount = 0.35 + abs(pulse) * 0.5 + min(0.35, amplitude * 0.7)
        return Capsule()
            .fill(Color(red: 0.26, green: 0.08, blue: 0.1).opacity(0.1 + Double(openAmount) * 0.12))
            .frame(width: width * 0.04, height: height * 0.009 * openAmount)
            .position(x: width * 0.514, y: height * 0.358)
            .blur(radius: 0.1)
            .allowsHitTesting(false)
    }

    private func wave(_ time: TimeInterval, period: TimeInterval) -> CGFloat {
        CGFloat(sin(time * .pi * 2 / period))
    }

    private func blinkProgress(at time: TimeInterval) -> CGFloat {
        let cycle = time.truncatingRemainder(dividingBy: 4.8)
        if cycle < 0.07 {
            return CGFloat(cycle / 0.07)
        }
        if cycle < 0.15 {
            return CGFloat(1 - (cycle - 0.07) / 0.08)
        }
        if !isSpeaking, cycle > 3.25, cycle < 3.36 {
            let local = cycle - 3.25
            return local < 0.055
                ? CGFloat(local / 0.055) * 0.62
                : CGFloat(1 - (local - 0.055) / 0.055) * 0.62
        }
        return 0
    }
}

private struct ZhiXiaHairMotionMask: Shape {
    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        var path = Path()

        path.addEllipse(in: CGRect(
            x: width * 0.22,
            y: height * 0.02,
            width: width * 0.52,
            height: height * 0.26
        ))
        path.addEllipse(in: CGRect(
            x: width * 0.18,
            y: height * 0.14,
            width: width * 0.22,
            height: height * 0.48
        ))
        path.addEllipse(in: CGRect(
            x: width * 0.54,
            y: height * 0.14,
            width: width * 0.32,
            height: height * 0.68
        ))

        return path
    }
}

#Preview("Animated ZhiXia") {
    AnimatedZhiXiaPortrait(width: 292, height: 326, phase: .speaking, expression: .shy, isSpeaking: true, amplitude: 0.4)
        .frame(width: 360, height: 420)
        .background(Color(red: 1.0, green: 0.91, blue: 0.95))
}

private struct ZhiXiaMouthCurve: Shape {
    let smile: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let start = CGPoint(x: rect.minX, y: rect.midY)
        let end = CGPoint(x: rect.maxX, y: rect.midY)
        let control = CGPoint(x: rect.midX, y: rect.midY + rect.height * smile)
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path
    }
}
