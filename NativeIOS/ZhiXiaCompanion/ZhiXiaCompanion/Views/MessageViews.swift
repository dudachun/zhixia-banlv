import SwiftUI
import UIKit

struct MessageRow: View {
    @EnvironmentObject private var store: CompanionStore
    let message: ChatMessage

    var body: some View {
        if message.kind == .callRecord {
            CallRecordRow(text: message.text)
        } else if message.kind == .sticker {
            ZhiXiaStickerRow(stickerID: ZhiXiaStickerID(rawValue: message.text) ?? .awkward)
        } else {
            HStack(alignment: .top, spacing: 8) {
                if message.speaker == .companion {
                    CompanionAvatar(size: 38)
                    if message.hasVoice {
                        companionVoiceContent
                    } else {
                        bubble
                    }
                    Spacer(minLength: 44)
                } else {
                    Spacer(minLength: 44)
                    bubble
                    UserAvatarView(profile: store.profile, size: 38)
                }
            }
        }
    }

    @ViewBuilder
    private var bubble: some View {
        AdaptiveTextBubble(
            text: displayText,
            fontSize: 16,
            textColor: ZhiXiaTheme.textPrimary,
            backgroundColor: bubbleColor,
            maxWidth: 260,
            horizontalPadding: 14,
            verticalPadding: 10,
            cornerRadius: 8,
            lineSpacing: 3
        )
    }

    private var companionVoiceContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 7) {
                Button {
                    store.playVoice(for: message.id)
                } label: {
                    HStack(spacing: 10) {
                        if store.loadingVoiceMessageID == message.id {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: store.activeVoiceMessageID == message.id ? "waveform.circle.fill" : "waveform")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(store.activeVoiceMessageID == message.id ? ZhiXiaTheme.accent : ZhiXiaTheme.textPrimary)
                        }

                        Text("\(message.voiceDuration)\"")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(ZhiXiaTheme.textPrimary)

                        Spacer(minLength: 20)
                    }
                    .padding(.horizontal, 14)
                    .frame(width: voiceBubbleWidth, height: 58)
                    .background(ZhiXiaTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放语音")

                Button {
                    store.toggleTranscript(for: message.id)
                } label: {
                    Image("transcript_badge")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(message.isTranscriptVisible ? ZhiXiaTheme.accent : ZhiXiaTheme.cardBackground, lineWidth: 1.5)
                        }
                        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(message.isTranscriptVisible ? "收起转文字" : "转文字")
            }

            if message.isTranscriptVisible {
                AdaptiveTextBubble(
                    text: displayText,
                    fontSize: 15,
                    textColor: ZhiXiaTheme.textPrimary,
                    backgroundColor: ZhiXiaTheme.cardBackground.opacity(0.92),
                    maxWidth: 248,
                    horizontalPadding: 13,
                    verticalPadding: 9,
                    cornerRadius: 8,
                    lineSpacing: 3
                )
            }
        }
    }

    private var displayText: String {
        guard message.speaker == .companion else { return message.text }
        let sanitized = SpeechTextSanitizer.removeStageDirections(from: message.text)
        return sanitized.isEmpty ? "我在。" : sanitized
    }

    private var bubbleColor: Color {
        message.speaker == .user ? ZhiXiaTheme.callGreen : ZhiXiaTheme.cardBackground
    }

    private var voiceBubbleWidth: CGFloat {
        CGFloat(min(245, max(118, 92 + message.voiceDuration * 4)))
    }
}

private struct AdaptiveTextBubble: View {
    let text: String
    let fontSize: CGFloat
    let textColor: Color
    let backgroundColor: Color
    let maxWidth: CGFloat
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let cornerRadius: CGFloat
    let lineSpacing: CGFloat

    var body: some View {
        Text(text)
            .font(.system(size: fontSize))
            .lineSpacing(lineSpacing)
            .foregroundStyle(textColor)
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .frame(width: textWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var textWidth: CGFloat {
        let availableWidth = max(1, maxWidth - horizontalPadding * 2)
        let font = UIFont.systemFont(ofSize: fontSize)
        let measuredWidth = (text as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        ).width
        return min(availableWidth, max(18, ceil(measuredWidth)))
    }
}

struct ZhiXiaStickerRow: View {
    let stickerID: ZhiXiaStickerID

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            CompanionAvatar(size: 38)

            Image(stickerID.assetName)
                .resizable()
                .scaledToFit()
                .frame(width: 154, height: 154)
                .accessibilityLabel(stickerID.title)

            Spacer(minLength: 44)
        }
    }
}

struct CallRecordRow: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 28)

            HStack(spacing: 6) {
                Image(systemName: "phone.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text(text)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(ZhiXiaTheme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ZhiXiaTheme.cardBackground.opacity(0.72), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Spacer(minLength: 28)
        }
        .padding(.vertical, 2)
    }
}

struct TypingIndicator: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            CompanionAvatar(size: 38)
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    Circle()
                        .fill(ZhiXiaTheme.textSecondary.opacity(0.7))
                        .frame(width: 6, height: 6)
                        .opacity(index == 1 ? 0.55 : 1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(ZhiXiaTheme.cardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Spacer()
        }
    }
}

struct CompanionAvatar: View {
    @EnvironmentObject private var store: CompanionStore
    let size: CGFloat

    var body: some View {
        Image(store.currentPersona.avatarAssetName)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay {
                Circle()
                    .stroke(ZhiXiaTheme.cardBackground, lineWidth: 2)
            }
            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
    }
}

struct UserAvatarView: View {
    let avatarID: String
    let customAvatarData: Data?
    let size: CGFloat

    init(profile: UserProfile, size: CGFloat) {
        self.avatarID = profile.avatarID
        self.customAvatarData = profile.customAvatarData
        self.size = size
    }

    init(avatarID: String, customAvatarData: Data? = nil, size: CGFloat) {
        self.avatarID = avatarID
        self.customAvatarData = customAvatarData
        self.size = size
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle()
                        .fill(color)
                    Text(initial)
                        .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle()
                .stroke(ZhiXiaTheme.cardBackground, lineWidth: 2)
        }
    }

    private var image: UIImage? {
        guard let customAvatarData else { return nil }
        return UIImage(data: customAvatarData)
    }

    private var color: Color {
        switch avatarID {
        case "sakura":
            return Color(red: 0.98, green: 0.52, blue: 0.68)
        case "mint":
            return Color(red: 0.32, green: 0.74, blue: 0.62)
        default:
            return Color(red: 0.38, green: 0.61, blue: 0.96)
        }
    }

    private var initial: String {
        switch avatarID {
        case "sakura":
            return "樱"
        case "mint":
            return "青"
        default:
            return "你"
        }
    }
}
