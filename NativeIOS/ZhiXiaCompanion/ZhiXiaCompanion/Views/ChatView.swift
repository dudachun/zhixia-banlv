import SwiftUI

struct ChatView: View {
    @EnvironmentObject private var store: CompanionStore
    @EnvironmentObject private var membershipStore: MembershipStore
    @Environment(\.dismiss) private var dismiss
    let openCall: () -> Void
    let openVideoCall: () -> Void
    @State private var draft = ""
    @State private var isShowingZhiDongVideoUnavailableAlert = false
    @FocusState private var isInputFocused: Bool

    init(
        openCall: @escaping () -> Void = {},
        openVideoCall: @escaping () -> Void = {}
    ) {
        self.openCall = openCall
        self.openVideoCall = openVideoCall
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(store.messages) { message in
                            MessageRow(message: message)
                                .id(message.id)
                        }

                        if store.isReplying {
                            TypingIndicator()
                                .id("typing")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 18)
                    .padding(.bottom, 12)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    isInputFocused = false
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: store.messages.count) { _, _ in
                    scrollToBottom(proxy)
                }
                .onChange(of: store.isReplying) { _, _ in
                    scrollToBottom(proxy)
                }
            }
        }
        .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth)
        .frame(maxWidth: .infinity)
        .background(ZhiXiaTheme.chatBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            inputBar
                .frame(maxWidth: ZhiXiaLayout.referencePhoneWidth)
                .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .top) {
            if let celebration = store.stageCelebration {
                RelationshipStageUpgradeToast(celebration: celebration)
                    .padding(.top, 66)
                    .padding(.horizontal, 24)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: celebration.id) {
                        try? await Task.sleep(for: .seconds(2.8))
                        await MainActor.run {
                            store.dismissStageCelebration(id: celebration.id)
                        }
                    }
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.84), value: store.stageCelebration?.id)
        .alert("功能开发中", isPresented: $isShowingZhiDongVideoUnavailableAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("知冬的视频通话正在开发中，敬请期待。")
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)
                    .frame(width: 44, height: 44)
            }

            Spacer()

            VStack(spacing: 3) {
                Text(store.currentPersona.displayName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)

                Text(store.relationshipProgress.stage.title(for: store.currentPersona))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)
            }

            Spacer()

            Button {
                isInputFocused = false
                if store.currentPersona.id == .zhixia {
                    if membershipStore.isPremium {
                        openVideoCall()
                    } else {
                        membershipStore.presentPaywall(.videoCall)
                    }
                } else {
                    isShowingZhiDongVideoUnavailableAlert = true
                }
            } label: {
                Image(systemName: "video.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ZhiXiaTheme.accent)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(store.currentPersona.id == .zhixia ? "和知夏视频通话" : "知冬视频通话开发中")
        }
        .padding(.horizontal, 6)
        .frame(height: 56)
        .background(ZhiXiaTheme.topBarBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(ZhiXiaTheme.separator)
                .frame(height: 0.5)
        }
    }

    private var inputBar: some View {
        VStack(spacing: 8) {
            if let errorMessage = store.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color(red: 0.72, green: 0.26, blue: 0.34))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(red: 1.0, green: 0.9, blue: 0.93), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 12)
            }

            if let voiceTipMessage = store.voiceTipMessage {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text(voiceTipMessage)
                        .font(.system(size: 13))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color(red: 0.56, green: 0.36, blue: 0.48))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(red: 1.0, green: 0.94, blue: 0.97), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 12)
            }

            HStack(spacing: 10) {
                TextField(
                    "",
                    text: $draft,
                    prompt: Text(store.currentPersona.chatPlaceholder).foregroundStyle(ZhiXiaTheme.placeholder)
                )
                    .focused($isInputFocused)
                    .lineLimit(1)
                    .font(.system(size: 16))
                    .foregroundStyle(.black.opacity(0.9))
                    .tint(ZhiXiaTheme.accent)
                    .padding(.horizontal, 13)
                    .frame(height: 38)
                    .background(ZhiXiaTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .submitLabel(.send)
                    .onSubmit(sendDraft)

                Button {
                    if canSend {
                        sendDraft()
                    } else {
                        isInputFocused = false
                        if membershipStore.isPremium {
                            openCall()
                        } else {
                            membershipStore.presentPaywall(.voiceCall)
                        }
                    }
                } label: {
                    Image(systemName: canSend ? "paperplane.fill" : "phone.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(ZhiXiaTheme.callGreen, in: Circle())
                }
                .accessibilityLabel(canSend ? "发送" : "打电话")
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(ZhiXiaTheme.inputBarBackground)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard membershipStore.canSendTextMessage(currentUserTextCount: store.userTextMessageCount) else {
            membershipStore.presentPaywall(.messageLimit)
            isInputFocused = false
            return
        }
        draft = ""
        store.send(text)
        isInputFocused = false
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.22)) {
                if store.isReplying {
                    proxy.scrollTo("typing", anchor: .bottom)
                } else if let last = store.messages.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }
}

struct RelationshipStageUpgradeToast: View {
    let celebration: RelationshipStageCelebration

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(ZhiXiaTheme.accent.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: "heart.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ZhiXiaTheme.accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("关系升温")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)

                Text(celebration.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ZhiXiaTheme.accent)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: 300)
        .background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(ZhiXiaTheme.accent.opacity(0.18), lineWidth: 1)
        }
        .shadow(color: ZhiXiaTheme.accent.opacity(0.14), radius: 12, y: 6)
        .accessibilityLabel("关系升温，\(celebration.title)")
    }
}
