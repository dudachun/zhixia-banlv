import PhotosUI
import SwiftUI
import UIKit

struct OnboardingView: View {
    @EnvironmentObject private var store: CompanionStore
    @State private var displayedText = ""
    @State private var nickname = ""
    @State private var selectedPersonaID: CompanionPersonaID?
    @State private var selectedAvatar = "sky"
    @State private var customAvatarData: Data?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isFinishing = false
    @State private var showIntroAlbum = false
    @FocusState private var isNameFocused: Bool

    var body: some View {
        ZStack {
            if showIntroAlbum, let selectedPersona {
                IntroAlbumView(persona: selectedPersona, nickname: UserNicknameValidator.normalized(nickname)) {
                    completeAfterIntroAlbum()
                }
                .transition(.opacity)
            } else if let selectedPersona {
                onboardingForm(persona: selectedPersona)
                    .transition(.opacity)
            } else {
                personaSelection
                    .transition(.opacity)
            }

            Color.black
                .opacity(isFinishing ? 1 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(isFinishing)
                .animation(.easeInOut(duration: 0.48), value: isFinishing)
        }
        .animation(.easeInOut(duration: 0.32), value: showIntroAlbum)
        .animation(.easeInOut(duration: 0.32), value: selectedPersonaID)
        .task(id: selectedPersonaID) {
            await runTypewriter()
        }
        .preferredColorScheme(.light)
    }

    private var selectedPersona: CompanionPersona? {
        selectedPersonaID?.persona
    }

    private var personaSelection: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 1.0, green: 0.94, blue: 0.97), Color(red: 0.95, green: 0.98, blue: 1.0)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer(minLength: 30)

                VStack(spacing: 8) {
                    Text("你想先遇见谁？")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .foregroundStyle(ZhiXiaTheme.textPrimary)

                    Text("选择之后，关系会从这里开始。")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                }
                .padding(.horizontal, 24)

                VStack(spacing: 14) {
                    personaCard(.zhixia)
                    personaCard(.zhidong)
                }
                .padding(.horizontal, 22)

                Spacer(minLength: 34)
            }
            .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private func personaCard(_ personaID: CompanionPersonaID) -> some View {
        let persona = personaID.persona

        return Button {
            selectedPersonaID = personaID
        } label: {
            HStack(spacing: 15) {
                Image(persona.halfbodyAssetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 92, height: 112)
                    .clipped()
                    .shadow(color: ZhiXiaTheme.accent.opacity(personaID == .zhixia ? 0.16 : 0.08), radius: 12, y: 8)

                VStack(alignment: .leading, spacing: 6) {
                    Text(persona.displayName)
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(ZhiXiaTheme.textPrimary)

                    Text(persona.roleName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ZhiXiaTheme.accent)

                    Text(persona.id == .zhixia ? "温柔、亲近，会慢慢记住你。" : "安静、可靠，会稳稳接住你。")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)
            }
            .padding(.horizontal, 16)
            .frame(height: 142)
            .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.82), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.07), radius: 16, y: 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("遇见\(persona.displayName)")
    }

    private func onboardingForm(persona: CompanionPersona) -> some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 1.0, green: 0.94, blue: 0.97), Color(red: 0.95, green: 0.98, blue: 1.0)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 26) {
                Spacer(minLength: 20)

                Image(persona.halfbodyAssetName)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 300)
                    .shadow(color: .pink.opacity(0.18), radius: 24, y: 14)

                Text(displayedText)
                    .font(.system(size: 21, weight: .medium, design: .rounded))
                    .foregroundStyle(.black.opacity(0.78))
                    .lineSpacing(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26)
                    .frame(minHeight: 154, alignment: .topLeading)

                VStack(spacing: 16) {
                    TextField(persona.nicknamePrompt, text: $nickname)
                        .focused($isNameFocused)
                        .submitLabel(.done)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.black.opacity(0.9))
                        .tint(Color(red: 0.94, green: 0.28, blue: 0.49))
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, 18)
                        .frame(height: 54)
                        .background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(nameBorderColor, lineWidth: 1)
                        }
                        .onChange(of: nickname) { _, newValue in
                            let filtered = UserNicknameValidator.filtered(newValue)
                            if filtered != newValue {
                                nickname = filtered
                            }
                        }

                    if let validationMessage {
                        Text(validationMessage)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.black.opacity(0.46))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack(spacing: 14) {
                        Button {
                            selectedAvatar = "sky"
                            customAvatarData = nil
                        } label: {
                            UserAvatarView(avatarID: "sky", customAvatarData: nil, size: 50)
                                .overlay {
                                    Circle()
                                        .stroke(customAvatarData == nil ? ZhiXiaTheme.callGreen : Color.clear, lineWidth: 3)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("默认头像")

                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            ZStack {
                                if let customAvatarData {
                                    UserAvatarView(avatarID: "custom", customAvatarData: customAvatarData, size: 50)
                                } else {
                                    Circle()
                                        .fill(.white.opacity(0.92))
                                        .frame(width: 50, height: 50)
                                        .overlay {
                                            Image(systemName: "plus")
                                                .font(.system(size: 22, weight: .semibold))
                                                .foregroundStyle(ZhiXiaTheme.accent)
                                        }
                                }
                            }
                            .overlay {
                                Circle()
                                    .stroke(customAvatarData != nil ? ZhiXiaTheme.callGreen : Color.black.opacity(0.08), lineWidth: customAvatarData != nil ? 3 : 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("上传头像")

                        Spacer()
                    }
                    .onChange(of: selectedPhotoItem) { _, newItem in
                        Task {
                            await loadAvatar(from: newItem)
                        }
                    }

                    Button {
                        finishOnboarding()
                    } label: {
                        Text(persona.onboardingSubmitTitle)
                            .font(.system(size: 18, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(canSubmit ? ZhiXiaTheme.callGreen : Color.gray.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .disabled(!canSubmit)
                }
                .padding(.horizontal, 24)
                .opacity(displayedText == persona.onboardingScript ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: displayedText == persona.onboardingScript)

                Spacer(minLength: 28)
            }
            .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private var canSubmit: Bool {
        UserNicknameValidator.isValid(nickname) && !isFinishing
    }

    private var validationMessage: String? {
        UserNicknameValidator.message(for: nickname)
    }

    private var nameBorderColor: Color {
        if nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Color.black.opacity(0.08)
        }

        return canSubmit ? ZhiXiaTheme.callGreen.opacity(0.55) : ZhiXiaTheme.accent.opacity(0.65)
    }

    private func runTypewriter() async {
        guard let selectedPersona else { return }
        displayedText = ""
        for character in selectedPersona.onboardingScript {
            displayedText.append(character)
            try? await Task.sleep(for: .milliseconds(34))
        }
    }

    private func finishOnboarding() {
        guard canSubmit else { return }
        isNameFocused = false
        isFinishing = true

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(520))
            showIntroAlbum = true
            isFinishing = false
        }
    }

    private func completeAfterIntroAlbum() {
        guard !isFinishing else { return }
        isFinishing = true

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(480))
            store.completeOnboarding(
                nickname: nickname,
                avatarID: selectedAvatar,
                customAvatarData: customAvatarData,
                personaID: selectedPersonaID ?? .zhixia
            )
        }
    }

    private func loadAvatar(from item: PhotosPickerItem?) async {
        guard let item,
              let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data),
              let avatarData = image.zhixiaAvatarJPEGData(maxPixel: 512) else {
            return
        }

        await MainActor.run {
            customAvatarData = avatarData
            selectedAvatar = "custom"
        }
    }
}

private extension UIImage {
    func zhixiaAvatarJPEGData(maxPixel: CGFloat) -> Data? {
        let longest = max(size.width, size.height)
        let scale = min(1, maxPixel / max(1, longest))
        let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: 0.82)
    }
}
