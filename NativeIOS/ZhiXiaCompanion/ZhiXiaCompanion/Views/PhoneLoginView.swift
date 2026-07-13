import Foundation
import SwiftUI

struct PhoneLoginView: View {
    @EnvironmentObject private var store: CompanionStore
    @FocusState private var focusedField: LoginField?

    @State private var phoneNumber = ""
    @State private var verificationCode = ""
    @State private var statusMessage = ""
    @State private var errorMessage = ""
    @State private var cooldownRemaining = 0
    @State private var codeRequestDates: [Date] = []
    @State private var isCaptchaPresented = false
    @State private var backgroundMotion = false
    @State private var isRequestingCode = false
    @State private var isLoggingIn = false

    private let countdownTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let appReviewPhoneNumber = "13800138000"
    private let appReviewVerificationCode = "123456"

    var body: some View {
        GeometryReader { proxy in
            let backgroundHeight = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom

            ZStack {
                animatedLoginBackground(width: proxy.size.width, height: backgroundHeight)

                VStack(spacing: 0) {
                    Spacer(minLength: proxy.size.height * 0.46)
                    loginPanel
                        .frame(width: proxy.size.width)
                        .padding(.bottom, max(proxy.safeAreaInsets.bottom + 18, 28))
                }

                if isCaptchaPresented {
                    CaptchaChallengeView {
                        isCaptchaPresented = false
                        Task {
                            await performCodeRequest()
                        }
                    } onCancel: {
                        isCaptchaPresented = false
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.22), value: isCaptchaPresented)
        }
        .preferredColorScheme(.light)
        .onReceive(countdownTimer) { _ in
            guard cooldownRemaining > 0 else { return }
            cooldownRemaining -= 1
        }
    }

    private func animatedLoginBackground(width: CGFloat, height: CGFloat) -> some View {
        let motionX: CGFloat = backgroundMotion ? -3 : 3
        let motionY: CGFloat = backgroundMotion ? -5 : 5
        let motionScale: CGFloat = backgroundMotion ? 1.04 : 1.026

        return ZStack {
            Image("zhixia_login_invite_background")
                .resizable()
                .scaledToFill()
                .frame(width: width, height: height)
                .scaleEffect(motionScale)
                .offset(x: motionX, y: motionY)
                .animation(.easeInOut(duration: 14).repeatForever(autoreverses: true), value: backgroundMotion)

            FloatingLoginParticles(isAnimated: backgroundMotion)

            LinearGradient(
                colors: [
                    Color.white.opacity(0.06),
                    Color.black.opacity(0.10),
                    Color.black.opacity(0.30)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(width: width, height: height)
        .clipped()
        .ignoresSafeArea()
        .onAppear {
            backgroundMotion = true
        }
    }

    private var loginPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("登录后选择相遇的人")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                Text("使用手机号进入你的专属陪伴空间")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))

                if store.settings.runtimeMode == .mock {
                    Text("开源演示模式：验证码固定为 123456，不会发送真实短信。")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
            }

            VStack(spacing: 12) {
                TextField("输入手机号", text: $phoneNumber)
                    .focused($focusedField, equals: .phone)
                    .keyboardType(.numberPad)
                    .textContentType(.telephoneNumber)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ZhiXiaTheme.textPrimary)
                    .tint(ZhiXiaTheme.accent)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onChange(of: phoneNumber) { _, newValue in
                        phoneNumber = filteredPhoneNumber(newValue)
                    }

                HStack(spacing: 10) {
                    TextField("验证码", text: $verificationCode)
                        .focused($focusedField, equals: .code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(ZhiXiaTheme.textPrimary)
                        .tint(ZhiXiaTheme.accent)
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onChange(of: verificationCode) { _, newValue in
                            verificationCode = String(newValue.filter(\.isNumber).prefix(6))
                        }

                    Button {
                        Task {
                            await requestVerificationCode()
                        }
                    } label: {
                        Text(codeButtonTitle)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 102, height: 48)
                            .background(codeButtonColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .disabled(!canRequestCode)
                    .accessibilityLabel("获取验证码")
                }

                if !errorMessage.isEmpty || !statusMessage.isEmpty {
                    Text(errorMessage.isEmpty ? statusMessage : errorMessage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(errorMessage.isEmpty ? .white.opacity(0.76) : Color(red: 1.0, green: 0.78, blue: 0.82))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    Task {
                        await login()
                    }
                } label: {
                    Text(isLoggingIn ? "登录中..." : "登录")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(canLogin ? ZhiXiaTheme.accent : Color.white.opacity(0.26), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .disabled(!canLogin)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
        .background(loginPanelGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.30), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.20), radius: 18, y: 10)
    }

    private var loginPanelGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.94, green: 0.28, blue: 0.49).opacity(0.34),
                Color(red: 0.72, green: 0.34, blue: 0.88).opacity(0.34),
                Color(red: 0.31, green: 0.20, blue: 0.62).opacity(0.34)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var canRequestCode: Bool {
        isPhoneValid && cooldownRemaining == 0 && !isRequestingCode && !isLoggingIn
    }

    private var canLogin: Bool {
        isPhoneValid && verificationCode.count == 6 && !isLoggingIn && !isRequestingCode
    }

    private var isPhoneValid: Bool {
        let digits = normalizedPhoneNumber
        return digits.count == 11 && digits.first == "1"
    }

    private var normalizedPhoneNumber: String {
        phoneNumber.filter(\.isNumber)
    }

    private var codeButtonTitle: String {
        if isRequestingCode {
            return "发送中"
        }
        return cooldownRemaining > 0 ? "\(cooldownRemaining)s" : "获取验证码"
    }

    private var codeButtonColor: Color {
        canRequestCode ? ZhiXiaTheme.accent : Color.white.opacity(0.28)
    }

    private func filteredPhoneNumber(_ rawValue: String) -> String {
        String(rawValue.filter(\.isNumber).prefix(11))
    }

    private func requestVerificationCode() async {
        guard isPhoneValid else {
            errorMessage = "请输入正确的手机号。"
            return
        }

        let now = Date()
        codeRequestDates = codeRequestDates.filter { now.timeIntervalSince($0) < 600 }
        if codeRequestDates.count >= 3 {
            focusedField = nil
            isCaptchaPresented = true
            return
        }

        await performCodeRequest(now: now)
    }

    private func performCodeRequest(now: Date = Date()) async {
        guard !isRequestingCode else { return }

        isRequestingCode = true
        errorMessage = ""
        statusMessage = ""
        defer {
            isRequestingCode = false
        }

        if normalizedPhoneNumber == appReviewPhoneNumber {
            codeRequestDates.append(now)
            cooldownRemaining = 60
            statusMessage = "验证码已发送，请注意查收。"
            focusedField = .code
            return
        }

        do {
            let response = try await SmsAuthService.sendCode(
                phoneNumber: normalizedPhoneNumber,
                settings: store.settings
            )
            codeRequestDates.append(now)
            cooldownRemaining = max(response.cooldownSeconds ?? 60, 1)
            statusMessage = "验证码已发送，请注意查收。"
            focusedField = .code
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "验证码暂时没有发送成功，请稍后再试。"
        }
    }

    private func login() async {
        guard isPhoneValid else {
            errorMessage = "请输入正确的手机号。"
            return
        }

        guard !isLoggingIn else { return }

        isLoggingIn = true
        errorMessage = ""
        statusMessage = ""
        defer {
            isLoggingIn = false
        }

        if normalizedPhoneNumber == appReviewPhoneNumber,
           verificationCode == appReviewVerificationCode {
            focusedField = nil
            store.completeVerifiedLogin(phoneNumber: normalizedPhoneNumber)
            return
        }

        do {
            let session = try await SmsAuthService.verifyCode(
                phoneNumber: normalizedPhoneNumber,
                code: verificationCode,
                settings: store.settings
            )
            focusedField = nil
            store.completeVerifiedLogin(phoneNumber: session.phoneNumber, loggedInAt: session.loggedInAt)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "登录失败，请稍后再试。"
        }
    }

    private enum LoginField: Hashable {
        case phone
        case code
    }
}

private struct FloatingLoginParticles: View {
    var isAnimated: Bool

    private let particles: [LoginParticle] = [
        LoginParticle(x: 0.16, y: 0.20, size: 5, opacity: 0.42, driftX: 10, driftY: -26, duration: 8.5),
        LoginParticle(x: 0.78, y: 0.18, size: 4, opacity: 0.34, driftX: -12, driftY: -20, duration: 10.0),
        LoginParticle(x: 0.66, y: 0.34, size: 6, opacity: 0.30, driftX: 8, driftY: -28, duration: 12.0),
        LoginParticle(x: 0.25, y: 0.48, size: 3, opacity: 0.36, driftX: -8, driftY: -24, duration: 9.5),
        LoginParticle(x: 0.86, y: 0.56, size: 5, opacity: 0.28, driftX: -10, driftY: -30, duration: 11.5),
        LoginParticle(x: 0.12, y: 0.70, size: 4, opacity: 0.30, driftX: 12, driftY: -18, duration: 13.0)
    ]

    var body: some View {
        GeometryReader { proxy in
            ForEach(particles) { particle in
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                Color.white.opacity(particle.opacity),
                                Color(red: 1.0, green: 0.74, blue: 0.88).opacity(particle.opacity * 0.35),
                                Color.white.opacity(0)
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: particle.size * 2.2
                        )
                    )
                    .frame(width: particle.size * 2.6, height: particle.size * 2.6)
                    .position(
                        x: proxy.size.width * particle.x + (isAnimated ? particle.driftX : -particle.driftX * 0.35),
                        y: proxy.size.height * particle.y + (isAnimated ? particle.driftY : -particle.driftY * 0.25)
                    )
                    .animation(.easeInOut(duration: particle.duration).repeatForever(autoreverses: true), value: isAnimated)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct LoginParticle: Identifiable {
    let id = UUID()
    let x: CGFloat
    let y: CGFloat
    let size: CGFloat
    let opacity: Double
    let driftX: CGFloat
    let driftY: CGFloat
    let duration: Double
}

private struct VerifiedSmsSession {
    let phoneNumber: String
    let loggedInAt: Date
}

private struct SmsSendResponse: Decodable {
    let ok: Bool
    let cooldownSeconds: Int?
}

private struct SmsVerifyResponse: Decodable {
    let ok: Bool
    let phoneNumber: String
    let loggedInAt: Date
}

private struct SmsErrorEnvelope: Decodable {
    let error: SmsErrorDetail?
}

private struct SmsErrorDetail: Decodable {
    let message: String?
    let type: String?
}

private enum SmsAuthError: LocalizedError {
    case server(String)
    case invalidResponse
    case network

    var errorDescription: String? {
        switch self {
        case .server(let message):
            return message
        case .invalidResponse:
            return "验证码服务返回异常，请稍后再试。"
        case .network:
            return "网络连接异常，请稍后再试。"
        }
    }
}

private enum SmsAuthService {
    static func sendCode(phoneNumber: String, settings: AppSettings) async throws -> SmsSendResponse {
        if settings.runtimeMode == .mock {
            return SmsSendResponse(ok: true, cooldownSeconds: 60)
        }

        return try await request(
            endpoint: settings.smsCodeSendEndpoint,
            payload: ["phoneNumber": phoneNumber],
            responseType: SmsSendResponse.self
        )
    }

    static func verifyCode(phoneNumber: String, code: String, settings: AppSettings) async throws -> VerifiedSmsSession {
        if settings.runtimeMode == .mock {
            guard code == "123456" else {
                throw SmsAuthError.server("开源演示模式验证码固定为 123456。")
            }
            return VerifiedSmsSession(phoneNumber: phoneNumber, loggedInAt: Date())
        }

        let response = try await request(
            endpoint: settings.smsCodeVerifyEndpoint,
            payload: [
                "phoneNumber": phoneNumber,
                "code": code
            ],
            responseType: SmsVerifyResponse.self
        )
        guard response.ok else {
            throw SmsAuthError.invalidResponse
        }
        return VerifiedSmsSession(phoneNumber: response.phoneNumber, loggedInAt: response.loggedInAt)
    }

    private static func request<Response: Decodable>(
        endpoint: URL,
        payload: [String: String],
        responseType: Response.Type
    ) async throws -> Response {
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SmsAuthError.network
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw SmsAuthError.invalidResponse
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard (200..<300).contains(httpResponse.statusCode) else {
            if let envelope = try? decoder.decode(SmsErrorEnvelope.self, from: data),
               let message = envelope.error?.message,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SmsAuthError.server(message)
            }
            throw SmsAuthError.invalidResponse
        }

        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw SmsAuthError.invalidResponse
        }
    }
}

struct CaptchaChallengeView: View {
    let onComplete: () -> Void
    let onCancel: () -> Void

    @State private var progress = 0.0

    var body: some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("安全验证")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(ZhiXiaTheme.textPrimary)

                    Spacer()

                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(ZhiXiaTheme.textSecondary)
                            .frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("关闭图形验证")
                }

                Text("滑动完成验证后可以继续获取验证码。")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ZhiXiaTheme.textSecondary)

                Slider(value: $progress, in: 0...1)
                    .tint(ZhiXiaTheme.accent)
                    .onChange(of: progress) { _, newValue in
                        guard newValue >= 0.96 else { return }
                        progress = 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            onComplete()
                        }
                    }

                HStack {
                    Image(systemName: progress >= 0.96 ? "checkmark.circle.fill" : "arrow.right.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(progress >= 0.96 ? ZhiXiaTheme.callGreen : ZhiXiaTheme.accent)

                    Text(progress >= 0.96 ? "验证完成" : "向右滑动")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ZhiXiaTheme.textSecondary)
                }
            }
            .padding(18)
            .frame(maxWidth: 316)
            .background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.7), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
        }
    }
}

#Preview("Phone Login - iPhone 16", traits: .fixedLayout(width: 393, height: 852)) {
    PhoneLoginView()
        .environmentObject(
            CompanionStore(
                storage: LocalStorage(defaults: .previewEmpty),
                automaticallyWarmUpVoice: false,
                automaticallyScheduleProactiveMessages: false
            )
        )
}
