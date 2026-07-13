import SwiftUI
import UIKit

struct IntroAlbumView: View {
    let persona: CompanionPersona
    let nickname: String
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedIndex = 0
    @State private var typedCaption = ""

    private let pageAnimation = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.62)

    init(persona: CompanionPersona = .zhixia, nickname: String, onFinish: @escaping () -> Void) {
        self.persona = persona
        self.nickname = nickname
        self.onFinish = onFinish
    }

    private var photos: [ZhiXiaAlbumPhoto] {
        ZhiXiaAlbumPhoto.all(for: persona.id)
    }

    var body: some View {
        GeometryReader { proxy in
            let viewportWidth = min(proxy.size.width, UIScreen.main.bounds.width)
            let layoutWidth = ZhiXiaLayout.contentWidth(for: viewportWidth)
            let current = photos[selectedIndex]
            let stageHeight = min(proxy.size.height * 0.52, layoutWidth * 1.22)
            let safeTop = max(proxy.safeAreaInsets.top + 10, 24)
            let safeBottom = max(proxy.safeAreaInsets.bottom + 14, 22)

            ZStack {
                FluidAlbumBackground(photo: current, reduceMotion: reduceMotion)

                VStack(spacing: 0) {
                    albumHeader(current)
                        .padding(.top, safeTop)

                    Spacer(minLength: 10)

                    albumPhoto(current, layoutWidth: layoutWidth, stageHeight: stageHeight)
                        .padding(.top, 4)

                    Spacer(minLength: 12)

                    albumDialogue(current)
                        .frame(width: max(0, layoutWidth - 34))
                        .padding(.bottom, safeBottom)
                }
                .frame(width: layoutWidth, height: proxy.size.height, alignment: .top)
                .frame(width: viewportWidth, height: proxy.size.height, alignment: .center)
            }
            .frame(width: viewportWidth, height: proxy.size.height, alignment: .center)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .task(id: selectedIndex) {
            await typeCaption(for: photos[selectedIndex].caption)
        }
        .preferredColorScheme(.light)
    }

    private func albumHeader(_ photo: ZhiXiaAlbumPhoto) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text("初见\(persona.displayName)")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)

                Text("\(nickname.isEmpty ? "你" : nickname)，\(persona.introSubtitle)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }

            Spacer(minLength: 14)

            Button {
                onFinish()
            } label: {
                Text("跳过")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .padding(.top, 7)
            .accessibilityLabel("跳过相册")
        }
        .padding(.horizontal, 24)
    }

    private func albumPhoto(_ photo: ZhiXiaAlbumPhoto, layoutWidth: CGFloat, stageHeight: CGFloat) -> some View {
        let art = photo.artDirection
        let photoWidth = min(max(0, layoutWidth - 44), 338)
        let photoHeight = min(stageHeight, photoWidth * art.heightRatio)

        return TimelineView(.animation) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let driftX = CGFloat(sin(time * 0.32 + art.motionPhase)) * 5
            let driftY = CGFloat(cos(time * 0.27 + art.motionPhase)) * 4
            let breathingScale = 1 + CGFloat(sin(time * 0.42 + art.motionPhase)) * 0.008
            let rotation = art.rotation + sin(time * 0.24 + art.motionPhase) * 0.45

            ZStack {
                Image(photo.assetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: photoWidth, height: photoHeight)
                    .scaleEffect(art.imageScale, anchor: art.anchor)
                    .offset(
                        x: art.imageOffsetX * photoWidth,
                        y: art.imageOffsetY * photoHeight
                    )
                    .frame(width: photoWidth, height: photoHeight)
                    .clipped()

                LinearGradient(
                    colors: [
                        .white.opacity(0.16),
                        .clear,
                        ZhiXiaTheme.accent.opacity(0.08)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .allowsHitTesting(false)
            }
            .frame(width: photoWidth, height: photoHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(0.92), lineWidth: 2)
            }
            .shadow(color: ZhiXiaTheme.accent.opacity(0.16), radius: 20, y: 12)
            .shadow(color: Color(red: 0.38, green: 0.55, blue: 0.72).opacity(0.10), radius: 28, y: -8)
            .scaleEffect(reduceMotion ? 1 : breathingScale)
            .rotationEffect(.degrees(reduceMotion ? art.rotation : rotation))
            .offset(x: reduceMotion ? 0 : driftX, y: reduceMotion ? 0 : driftY)
            .id(photo.id)
            .transition(
                .asymmetric(
                    insertion: .opacity
                        .combined(with: .scale(scale: reduceMotion ? 1 : 0.965, anchor: .bottom))
                        .combined(with: .offset(y: reduceMotion ? 0 : 18)),
                    removal: .opacity
                        .combined(with: .scale(scale: reduceMotion ? 1 : 1.035, anchor: .top))
                )
            )
            .animation(pageAnimation, value: selectedIndex)
            .accessibilityLabel(photo.title)
        }
    }

    private func albumDialogue(_ photo: ZhiXiaAlbumPhoto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(photo.title)
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .foregroundStyle(ZhiXiaTheme.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.84)
                .id("title-\(photo.id)")
                .transition(.opacity.combined(with: .move(edge: .bottom)))

            Text(typedCaption.isEmpty ? photo.caption : typedCaption)
                .font(.system(size: 16, weight: .medium, design: .rounded))
                .foregroundStyle(Color.black.opacity(0.68))
                .lineSpacing(5)
                .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
                .contentTransition(.opacity)

            HStack(alignment: .center, spacing: 12) {
                albumProgress

                Spacer(minLength: 14)

                Button {
                    advanceOrFinish()
                } label: {
                    Text(selectedIndex == photos.count - 1 ? "进入消息" : "下一页")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(ZhiXiaTheme.accent)
                        .padding(.vertical, 4)
                        .contentTransition(.opacity)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(selectedIndex == photos.count - 1 ? "进入消息" : "下一页")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 17)
        .padding(.bottom, 14)
        .background(
            LinearGradient(
                colors: [
                    Color.white.opacity(0.82),
                    Color(red: 1.0, green: 0.94, blue: 0.97).opacity(0.78)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.72), lineWidth: 1)
        }
        .shadow(color: ZhiXiaTheme.accent.opacity(0.10), radius: 18, y: 8)
    }

    private var albumProgress: some View {
        HStack(spacing: 6) {
            ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                Button {
                    withAnimation(pageAnimation) {
                        selectedIndex = index
                    }
                } label: {
                    Capsule()
                        .fill(index == selectedIndex ? ZhiXiaTheme.accent : Color.black.opacity(0.16))
                        .frame(width: index == selectedIndex ? 18 : 6, height: 6)
                        .animation(pageAnimation, value: selectedIndex)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(index + 1) 张，\(photo.title)")
            }
        }
    }

    private func advanceOrFinish() {
        if selectedIndex >= photos.count - 1 {
            onFinish()
            return
        }

        withAnimation(pageAnimation) {
            selectedIndex += 1
        }
    }

    private func typeCaption(for caption: String) async {
        await MainActor.run {
            typedCaption = ""
        }

        for character in caption {
            guard !Task.isCancelled else { return }
            await MainActor.run {
                typedCaption.append(character)
            }
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 1 : 26))
        }
    }
}

private struct FluidAlbumBackground: View {
    let photo: ZhiXiaAlbumPhoto
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            Image(photo.assetName)
                .resizable()
                .scaledToFill()
                .scaleEffect(1.16)
                .blur(radius: 36)
                .opacity(0.30)
                .ignoresSafeArea()

            TimelineView(.animation) { timeline in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                FluidAlbumRibbons(time: time)
                    .opacity(reduceMotion ? 0.54 : 0.74)
            }
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color(red: 1.0, green: 0.955, blue: 0.982).opacity(0.88),
                    Color(red: 0.93, green: 0.985, blue: 1.0).opacity(0.70),
                    Color(red: 1.0, green: 0.925, blue: 0.955).opacity(0.90)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .blendMode(.screen)
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    .clear,
                    Color.white.opacity(0.20),
                    Color(red: 1.0, green: 0.91, blue: 0.95).opacity(0.34)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }
}

private struct FluidAlbumRibbons: View {
    let time: TimeInterval

    var body: some View {
        Canvas { context, size in
            context.addFilter(.blur(radius: 30))

            drawRibbon(
                in: &context,
                size: size,
                baseY: size.height * 0.18,
                height: size.height * 0.45,
                phase: time * 0.22,
                colors: [
                    ZhiXiaTheme.accent.opacity(0.28),
                    Color(red: 0.74, green: 0.90, blue: 1.0).opacity(0.23)
                ]
            )

            drawRibbon(
                in: &context,
                size: size,
                baseY: size.height * 0.46,
                height: size.height * 0.38,
                phase: time * -0.18 + 1.4,
                colors: [
                    Color(red: 1.0, green: 0.74, blue: 0.82).opacity(0.24),
                    Color(red: 0.82, green: 0.96, blue: 1.0).opacity(0.18)
                ]
            )

            drawRibbon(
                in: &context,
                size: size,
                baseY: size.height * 0.68,
                height: size.height * 0.28,
                phase: time * 0.15 + 2.2,
                colors: [
                    Color.white.opacity(0.34),
                    ZhiXiaTheme.accent.opacity(0.16)
                ]
            )
        }
        .drawingGroup()
    }

    private func drawRibbon(
        in context: inout GraphicsContext,
        size: CGSize,
        baseY: CGFloat,
        height: CGFloat,
        phase: Double,
        colors: [Color]
    ) {
        let width = size.width
        let waveA = CGFloat(sin(phase)) * 26
        let waveB = CGFloat(cos(phase * 0.8)) * 34
        let waveC = CGFloat(sin(phase * 1.25 + 0.7)) * 22

        var path = Path()
        path.move(to: CGPoint(x: -width * 0.18, y: baseY + waveA))
        path.addCurve(
            to: CGPoint(x: width * 0.42, y: baseY + waveB),
            control1: CGPoint(x: width * 0.10, y: baseY - height * 0.42 + waveB),
            control2: CGPoint(x: width * 0.28, y: baseY + height * 0.30 + waveA)
        )
        path.addCurve(
            to: CGPoint(x: width * 1.18, y: baseY + waveC),
            control1: CGPoint(x: width * 0.66, y: baseY - height * 0.24 + waveC),
            control2: CGPoint(x: width * 0.88, y: baseY + height * 0.20 + waveB)
        )
        path.addLine(to: CGPoint(x: width * 1.18, y: baseY + height))
        path.addCurve(
            to: CGPoint(x: -width * 0.18, y: baseY + height * 0.82),
            control1: CGPoint(x: width * 0.82, y: baseY + height * 1.18 + waveA),
            control2: CGPoint(x: width * 0.24, y: baseY + height * 0.58 + waveC)
        )
        path.closeSubpath()

        context.fill(
            path,
            with: .linearGradient(
                Gradient(colors: colors),
                startPoint: CGPoint(x: 0, y: baseY - height * 0.35),
                endPoint: CGPoint(x: width, y: baseY + height)
            )
        )
    }
}

private struct AlbumArtDirection {
    let imageScale: CGFloat
    let imageOffsetX: CGFloat
    let imageOffsetY: CGFloat
    let heightRatio: CGFloat
    let anchor: UnitPoint
    let rotation: Double
    let motionPhase: Double
}

private extension ZhiXiaAlbumPhoto {
    var artDirection: AlbumArtDirection {
        switch id {
        case "beach":
            AlbumArtDirection(
                imageScale: 1.03,
                imageOffsetX: -0.01,
                imageOffsetY: 0.00,
                heightRatio: 1.30,
                anchor: .center,
                rotation: -1.2,
                motionPhase: 0.3
            )
        case "bookstore":
            AlbumArtDirection(
                imageScale: 1.10,
                imageOffsetX: -0.04,
                imageOffsetY: 0.04,
                heightRatio: 1.24,
                anchor: .bottom,
                rotation: 0.8,
                motionPhase: 1.0
            )
        case "rain":
            AlbumArtDirection(
                imageScale: 1.04,
                imageOffsetX: -0.01,
                imageOffsetY: 0.00,
                heightRatio: 1.30,
                anchor: .center,
                rotation: 1.1,
                motionPhase: 1.8
            )
        case "flower":
            AlbumArtDirection(
                imageScale: 1.08,
                imageOffsetX: -0.02,
                imageOffsetY: 0.03,
                heightRatio: 1.24,
                anchor: .bottom,
                rotation: -0.7,
                motionPhase: 2.6
            )
        case "window":
            AlbumArtDirection(
                imageScale: 1.12,
                imageOffsetX: -0.03,
                imageOffsetY: 0.06,
                heightRatio: 1.22,
                anchor: .bottom,
                rotation: 0.6,
                motionPhase: 3.4
            )
        case "home":
            AlbumArtDirection(
                imageScale: 1.04,
                imageOffsetX: 0.00,
                imageOffsetY: 0.00,
                heightRatio: 1.28,
                anchor: .bottom,
                rotation: -0.4,
                motionPhase: 4.2
            )
        default:
            AlbumArtDirection(
                imageScale: 1.04,
                imageOffsetX: 0,
                imageOffsetY: 0,
                heightRatio: 1.28,
                anchor: .center,
                rotation: 0,
                motionPhase: 0
            )
        }
    }
}

#Preview("Intro Album - iPhone 16", traits: .fixedLayout(width: 393, height: 852)) {
    IntroAlbumView(nickname: "大城") {}
}

#Preview("Intro Album - iPhone 17", traits: .fixedLayout(width: 402, height: 874)) {
    IntroAlbumView(nickname: "大城") {}
}

#Preview("Intro Album - iPhone 17 Pro", traits: .fixedLayout(width: 402, height: 874)) {
    IntroAlbumView(nickname: "大城") {}
}
