import AVFoundation
import SwiftUI
import UIKit

struct LaunchIntroVideoView: View {
    let onFinish: () -> Void

    @State private var isBlackoutVisible = false
    @State private var introStartedAt = Date()
    @State private var finishRequested = false

    private let minimumVisibleSeconds: TimeInterval = 9.5
    private let fallbackFinishMilliseconds = 11_000

    var body: some View {
        GeometryReader { proxy in
            let videoSize = introVideoSize(in: proxy.size)
            let backgroundHeight = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom

            ZStack {
                Image("zhixia_video_sofa_base")
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: backgroundHeight)
                    .blur(radius: 10)
                    .overlay(Color.white.opacity(0.16))
                    .clipped()
                    .ignoresSafeArea()

                ZStack {
                    Image("zhixia_first_launch_intro_poster")
                        .resizable()
                        .scaledToFill()
                        .frame(width: videoSize.width, height: videoSize.height)
                        .clipped()

                    LaunchIntroVideoPlayer(
                        resourceName: "zhixia_first_launch_intro",
                        fileExtension: "mov",
                        onFinish: handleVideoFinished
                    )
                    .frame(width: videoSize.width, height: videoSize.height)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.82), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.22), radius: 28, y: 16)
                .offset(y: -50)
                .accessibilityLabel("开场视频")

                Color.black
                    .opacity(isBlackoutVisible ? 1 : 0)
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.18), value: isBlackoutVisible)
            }
        }
        .preferredColorScheme(.light)
        .task {
            introStartedAt = Date()
            try? await Task.sleep(for: .milliseconds(fallbackFinishMilliseconds))
            handleVideoFinished()
        }
    }

    private func introVideoSize(in containerSize: CGSize) -> CGSize {
        let maxWidth = containerSize.width * 0.8
        let maxHeight = containerSize.height * 0.8
        let aspectRatio = 720.0 / 1084.0
        let width = min(maxWidth, maxHeight * aspectRatio)
        return CGSize(width: width, height: width / aspectRatio)
    }

    private func handleVideoFinished() {
        guard !finishRequested else { return }
        finishRequested = true

        let elapsedSeconds = Date().timeIntervalSince(introStartedAt)
        let remainingMilliseconds = max(0, Int((minimumVisibleSeconds - elapsedSeconds) * 1000))

        Task { @MainActor in
            if remainingMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(remainingMilliseconds))
            }
            isBlackoutVisible = true
            try? await Task.sleep(for: .milliseconds(300))
            onFinish()
        }
    }
}

private struct LaunchIntroVideoPlayer: UIViewRepresentable {
    let resourceName: String
    let fileExtension: String
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.backgroundColor = UIColor.clear.cgColor
        context.coordinator.configure(resourceName: resourceName, fileExtension: fileExtension, in: view)
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        context.coordinator.onFinish = onFinish
        context.coordinator.configure(resourceName: resourceName, fileExtension: fileExtension, in: uiView)
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }

    final class Coordinator {
        var onFinish: () -> Void
        private var configuredResourceName: String?
        private var configuredExtension: String?
        private var player: AVPlayer?
        private var endObserver: NSObjectProtocol?

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func configure(resourceName: String, fileExtension: String, in view: PlayerContainerView) {
            guard configuredResourceName != resourceName || configuredExtension != fileExtension else {
                player?.play()
                return
            }

            stop()
            configuredResourceName = resourceName
            configuredExtension = fileExtension

            guard let url = Bundle.main.url(forResource: resourceName, withExtension: fileExtension) else {
                print("LaunchIntroVideoPlayer missing resource: \(resourceName).\(fileExtension)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.onFinish()
                }
                return
            }

            let item = AVPlayerItem(url: url)
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .pause
            view.playerLayer.player = player
            self.player = player

            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                self?.onFinish()
            }

            player.play()
        }

        func stop() {
            player?.pause()
            player = nil
            configuredResourceName = nil
            configuredExtension = nil
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
        }
    }
}

#Preview("Launch Intro - iPhone 16", traits: .fixedLayout(width: 393, height: 852)) {
    LaunchIntroVideoView {}
}
