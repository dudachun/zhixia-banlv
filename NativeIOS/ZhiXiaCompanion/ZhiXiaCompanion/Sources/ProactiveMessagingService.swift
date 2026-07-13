import Foundation
import SwiftUI
import UIKit
import UserNotifications

extension Notification.Name {
    static let zhiXiaProactiveNotificationTapped = Notification.Name("zhiXiaProactiveNotificationTapped")
}

enum ZhiXiaProactiveNotification {
    static let identifierPrefix = "zhixia.proactive."
    static let messageIDKey = "zhixia_proactive_message_id"
    static let messageTextKey = "zhixia_proactive_message_text"
    static let messageKindKey = "zhixia_proactive_message_kind"
    static let batchIDKey = "zhixia_proactive_batch_id"
    static let messageIndexKey = "zhixia_proactive_message_index"
    static let scheduledAtKey = "zhixia_proactive_scheduled_at"
    private static let pendingMessageIDKey = "zhixia.pendingProactiveNotificationID"
    private static let pendingMessageTextKey = "zhixia.pendingProactiveNotificationText"
    private static let pendingMessageKindKey = "zhixia.pendingProactiveNotificationKind"
    private static let pendingBatchIDKey = "zhixia.pendingProactiveNotificationBatchID"
    private static let pendingMessageIndexKey = "zhixia.pendingProactiveNotificationIndex"
    private static let pendingScheduledAtKey = "zhixia.pendingProactiveNotificationScheduledAt"
    private static let scheduledMessagesKey = "zhixia.scheduledProactiveMessages"

    static func isProactive(identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }

    static func savePending(userInfo: [AnyHashable: Any]) {
        guard let messageID = userInfo[messageIDKey] as? String,
              let messageText = userInfo[messageTextKey] as? String else {
            return
        }

        UserDefaults.standard.set(messageID, forKey: pendingMessageIDKey)
        UserDefaults.standard.set(messageText, forKey: pendingMessageTextKey)
        saveOptional(userInfo[messageKindKey] as? String, forKey: pendingMessageKindKey)
        saveOptional(userInfo[batchIDKey] as? String, forKey: pendingBatchIDKey)
        saveOptional(userInfo[messageIndexKey] as? Int, forKey: pendingMessageIndexKey)
        saveOptional(userInfo[scheduledAtKey] as? TimeInterval, forKey: pendingScheduledAtKey)
    }

    static func takePendingUserInfo() -> [AnyHashable: Any]? {
        let defaults = UserDefaults.standard
        guard let messageID = defaults.string(forKey: pendingMessageIDKey),
              let messageText = defaults.string(forKey: pendingMessageTextKey) else {
            return nil
        }

        defaults.removeObject(forKey: pendingMessageIDKey)
        defaults.removeObject(forKey: pendingMessageTextKey)
        defer {
            defaults.removeObject(forKey: pendingMessageKindKey)
            defaults.removeObject(forKey: pendingBatchIDKey)
            defaults.removeObject(forKey: pendingMessageIndexKey)
            defaults.removeObject(forKey: pendingScheduledAtKey)
        }

        var userInfo: [AnyHashable: Any] = [
            messageIDKey: messageID,
            messageTextKey: messageText
        ]
        if let messageKind = defaults.string(forKey: pendingMessageKindKey) {
            userInfo[messageKindKey] = messageKind
        }
        if let batchID = defaults.string(forKey: pendingBatchIDKey) {
            userInfo[batchIDKey] = batchID
        }
        if defaults.object(forKey: pendingMessageIndexKey) != nil {
            userInfo[messageIndexKey] = defaults.integer(forKey: pendingMessageIndexKey)
        }
        if defaults.object(forKey: pendingScheduledAtKey) != nil {
            userInfo[scheduledAtKey] = defaults.double(forKey: pendingScheduledAtKey)
        }
        return userInfo
    }

    static func clearPendingUserInfo() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: pendingMessageIDKey)
        defaults.removeObject(forKey: pendingMessageTextKey)
        defaults.removeObject(forKey: pendingMessageKindKey)
        defaults.removeObject(forKey: pendingBatchIDKey)
        defaults.removeObject(forKey: pendingMessageIndexKey)
        defaults.removeObject(forKey: pendingScheduledAtKey)
    }

    static func clearPersistedState() {
        clearPendingUserInfo()
        UserDefaults.standard.removeObject(forKey: scheduledMessagesKey)
    }

    static func userInfo(for message: ZhiXiaProactiveScheduledMessage) -> [AnyHashable: Any] {
        [
            messageIDKey: message.id,
            messageTextKey: message.text,
            messageKindKey: message.kind,
            batchIDKey: message.batchID,
            messageIndexKey: message.index,
            scheduledAtKey: message.scheduledAt.timeIntervalSince1970
        ]
    }

    static func scheduledMessage(from userInfo: [AnyHashable: Any]) -> ZhiXiaProactiveScheduledMessage? {
        guard let messageID = userInfo[messageIDKey] as? String,
              let messageText = userInfo[messageTextKey] as? String else {
            return nil
        }

        let kind = userInfo[messageKindKey] as? String ?? ChatMessageKind.text.rawValue
        let batchID = userInfo[batchIDKey] as? String ?? messageID
        let index = userInfo[messageIndexKey] as? Int ?? 0
        let scheduledAtInterval = userInfo[scheduledAtKey] as? TimeInterval ?? Date().timeIntervalSince1970

        return ZhiXiaProactiveScheduledMessage(
            id: messageID,
            batchID: batchID,
            text: messageText,
            kind: kind,
            scheduledAt: Date(timeIntervalSince1970: scheduledAtInterval),
            index: index
        )
    }

    static func saveScheduledMessages(_ messages: [ZhiXiaProactiveScheduledMessage], now: Date = Date()) {
        guard !messages.isEmpty else { return }

        let cutoff = now.addingTimeInterval(-14 * 24 * 60 * 60)
        var merged = Dictionary(uniqueKeysWithValues: scheduledMessages()
            .filter { $0.scheduledAt >= cutoff }
            .map { ($0.id, $0) })

        for message in messages {
            merged[message.id] = message
        }

        saveScheduledMessages(Array(merged.values).sorted { lhs, rhs in
            if lhs.scheduledAt == rhs.scheduledAt {
                return lhs.index < rhs.index
            }
            return lhs.scheduledAt < rhs.scheduledAt
        })
    }

    static func dueScheduledMessages(now: Date = Date(), batchID: String? = nil) -> [ZhiXiaProactiveScheduledMessage] {
        scheduledMessages()
            .filter { message in
                message.scheduledAt <= now && (batchID == nil || message.batchID == batchID)
            }
            .sorted { lhs, rhs in
                if lhs.scheduledAt == rhs.scheduledAt {
                    return lhs.index < rhs.index
                }
                return lhs.scheduledAt < rhs.scheduledAt
            }
    }

    static func removeScheduledMessages(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        saveScheduledMessages(scheduledMessages().filter { !ids.contains($0.id) })
    }

    private static func scheduledMessages() -> [ZhiXiaProactiveScheduledMessage] {
        guard let data = UserDefaults.standard.data(forKey: scheduledMessagesKey) else { return [] }
        return (try? JSONDecoder().decode([ZhiXiaProactiveScheduledMessage].self, from: data)) ?? []
    }

    private static func saveScheduledMessages(_ messages: [ZhiXiaProactiveScheduledMessage]) {
        guard let data = try? JSONEncoder().encode(messages) else { return }
        UserDefaults.standard.set(data, forKey: scheduledMessagesKey)
    }

    private static func saveOptional(_ value: Any?, forKey key: String) {
        if let value {
            UserDefaults.standard.set(value, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

struct ZhiXiaProactiveScheduledMessage: Codable, Equatable {
    let id: String
    let batchID: String
    let text: String
    let kind: String
    let scheduledAt: Date
    let index: Int

    var chatKind: ChatMessageKind {
        ChatMessageKind(rawValue: kind) ?? .text
    }

    var notificationBody: String {
        guard chatKind == .sticker else {
            return text
        }

        let sticker = ZhiXiaStickerID(rawValue: text) ?? .awkward
        return "[表情] \(sticker.title)"
    }

    var notificationIdentifier: String {
        "\(ZhiXiaProactiveNotification.identifierPrefix)\(id)"
    }
}

final class ZhiXiaNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        guard ZhiXiaProactiveNotification.isProactive(identifier: notification.request.identifier) else {
            return []
        }

        return [.banner, .sound, .badge]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard ZhiXiaProactiveNotification.isProactive(identifier: response.notification.request.identifier) else {
            return
        }

        ZhiXiaProactiveNotification.savePending(userInfo: response.notification.request.content.userInfo)
        NotificationCenter.default.post(
            name: .zhiXiaProactiveNotificationTapped,
            object: nil,
            userInfo: response.notification.request.content.userInfo
        )
    }
}

struct ProactiveNotificationScheduler {
    private let center = UNUserNotificationCenter.current()

    func removeAllPendingProactiveNotifications() {
        Task {
            await removePendingProactiveNotifications()
        }
    }

    func refreshSchedule(
        profile: UserProfile,
        relationshipMemory: RelationshipMemory,
        relationshipProgress: RelationshipProgress,
        messages: [ChatMessage]
    ) async {
        guard !ProcessInfo.processInfo.arguments.contains("-openIntroAlbumForVisualCheck") else { return }
        guard profile.isConfigured else { return }
        guard await requestAuthorizationIfNeeded() else { return }

        await removePendingProactiveNotifications()

        let plans = ProactiveMessagePlanner.plans(
            profile: profile,
            relationshipMemory: relationshipMemory,
            relationshipProgress: relationshipProgress,
            messages: messages,
            now: Date()
        )
        ZhiXiaProactiveNotification.saveScheduledMessages(plans.map(\.message))

        for plan in plans {
            let content = UNMutableNotificationContent()
            content.title = profile.companionPersona.displayName
            content.body = plan.message.notificationBody
            content.sound = .default
            content.badge = 1
            content.userInfo = ZhiXiaProactiveNotification.userInfo(for: plan.message)

            let request = UNNotificationRequest(
                identifier: plan.message.notificationIdentifier,
                content: content,
                trigger: plan.trigger
            )
            await add(request)
        }
    }

    private func requestAuthorizationIfNeeded() async -> Bool {
        let settings = await notificationSettings()

        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return await requestAuthorization()
        @unknown default:
            return false
        }
    }

    private func notificationSettings() async -> UNNotificationSettings {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: settings)
            }
        }
    }

    private func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    private func removePendingProactiveNotifications() async {
        let pending = await pendingNotificationRequests()
        let identifiers = pending
            .map(\.identifier)
            .filter(ZhiXiaProactiveNotification.isProactive)

        guard !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func pendingNotificationRequests() async -> [UNNotificationRequest] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                continuation.resume(returning: requests)
            }
        }
    }

    private func add(_ request: UNNotificationRequest) async {
        await withCheckedContinuation { continuation in
            center.add(request) { _ in
                continuation.resume()
            }
        }
    }
}

private struct ProactiveNotificationPlan {
    let message: ZhiXiaProactiveScheduledMessage
    let trigger: UNNotificationTrigger
}

private struct ProactiveMessageDraft: Equatable {
    let kind: ChatMessageKind
    let text: String

    static func text(_ value: String) -> ProactiveMessageDraft {
        ProactiveMessageDraft(kind: .text, text: value)
    }

    static func sticker(_ id: ZhiXiaStickerID) -> ProactiveMessageDraft {
        ProactiveMessageDraft(kind: .sticker, text: id.rawValue)
    }
}

private enum ProactiveMessagePlanner {
    static func plans(
        profile: UserProfile,
        relationshipMemory: RelationshipMemory,
        relationshipProgress: RelationshipProgress,
        messages: [ChatMessage],
        now: Date
    ) -> [ProactiveNotificationPlan] {
        let name = profile.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = name.isEmpty ? "你" : name
        let persona = profile.companionPersona
        let stage = relationshipProgress.stage
        let lastUserText = messages.last { $0.speaker == .user && $0.kind == .text }?.text ?? ""
        let recentEmotion = emotionalThread(from: lastUserText, persona: persona)
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        var results: [ProactiveNotificationPlan] = []
        var usedRecentEmotion = false

        for dayOffset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday) else { continue }

            for slot in dailySlots {
                guard let scheduledDate = calendar.date(
                    bySettingHour: slot.hour,
                    minute: slot.minute,
                    second: 0,
                    of: day
                ), scheduledDate > now.addingTimeInterval(90) else {
                    continue
                }

                let seed = seedValue(for: scheduledDate, slot: slot.kind)
                let profileNameForSlot = shouldAddressByName(seed: seed) ? safeName : "你"
                let emotionLine = usedRecentEmotion ? nil : recentEmotion
                let drafts = burstMessages(
                    slot: slot.kind,
                    persona: persona,
                    profileName: profileNameForSlot,
                    memory: relationshipMemory,
                    stage: stage,
                    recentEmotion: emotionLine,
                    seed: seed
                )
                usedRecentEmotion = usedRecentEmotion || emotionLine != nil
                let batchID = stableID(persona: persona, kind: slot.kind, date: scheduledDate)

                for (index, draft) in drafts.enumerated() {
                    let date = scheduledDate.addingTimeInterval(Double(index) * 9)
                    let components = calendar.dateComponents(
                        [.year, .month, .day, .hour, .minute, .second],
                        from: date
                    )
                    results.append(
                        ProactiveNotificationPlan(
                            message: ZhiXiaProactiveScheduledMessage(
                                id: "\(batchID).\(index)",
                                batchID: batchID,
                                text: draft.text,
                                kind: draft.kind.rawValue,
                                scheduledAt: date,
                                index: index
                            ),
                            trigger: UNCalendarNotificationTrigger(
                                dateMatching: components,
                                repeats: false
                            )
                        )
                    )
                }
            }
        }

        return Array(results.prefix(63))
    }

    private static func emotionalThread(from text: String, persona: CompanionPersona) -> [ProactiveMessageDraft]? {
        let normalized = text.normalizedForVoiceMatching

        if normalized.containsAny(["难过", "崩溃", "撑不住", "焦虑", "烦", "失眠", "累", "孤独", "想哭", "害怕"]) {
            if persona.id == .zhidong {
                return [
                    .text("还好吗"),
                    .text("我在这"),
                    .text("别硬撑")
                ]
            }

            return [
                .text("还好吗"),
                .text("我在"),
                .sticker(.hug)
            ]
        }

        if normalized.containsAny(["没人懂", "不想说话", "不想理人", "算了", "没意思"]) {
            if persona.id == .zhidong {
                return [
                    .text("不用解释"),
                    .text("我陪着"),
                    .sticker(.sincere)
                ]
            }

            return [
                .text("不用解释"),
                .text("我陪你"),
                .sticker(.sincere)
            ]
        }

        return nil
    }

    private static let dailySlots: [(kind: String, hour: Int, minute: Int)] = [
        ("morning", 9, 12),
        ("afternoon", 14, 36),
        ("night", 21, 18)
    ]

    private static func burstMessages(
        slot: String,
        persona: CompanionPersona,
        profileName: String,
        memory: RelationshipMemory,
        stage: RelationshipStage,
        recentEmotion: [ProactiveMessageDraft]?,
        seed: Int
    ) -> [ProactiveMessageDraft] {
        let count = burstCount(stage: stage, seed: seed)

        if let recentEmotion, !recentEmotion.isEmpty {
            return Array(recentEmotion.prefix(count))
        }

        var drafts: [ProactiveMessageDraft] = [
            .text(slotOpening(slot: slot, persona: persona, seed: seed))
        ]

        let candidates = rotatedUnique(
            [
                memoryBasedCheckIn(profileName: profileName, persona: persona, memory: memory, seed: seed),
                stageBasedCheckIn(slot: slot, persona: persona, profileName: profileName, stage: stage),
                .text(slotCareLine(slot: slot, persona: persona, seed: seed)),
                .text(slotFollowUp(slot: slot, persona: persona, seed: seed))
            ],
            seed: seed
        )
        drafts.append(contentsOf: candidates)

        if shouldIncludeSticker(stage: stage, seed: seed), count > 1 {
            let sticker = ProactiveMessageDraft.sticker(stickerForSlot(slot: slot, persona: persona, seed: seed))
            if drafts.count >= count {
                drafts[count - 1] = sticker
            } else {
                drafts.append(sticker)
            }
        }

        return Array(rotatedUnique(drafts, seed: seed).prefix(count))
    }

    private static func burstCount(stage: RelationshipStage, seed: Int) -> Int {
        switch stage {
        case .firstMeet:
            return seed.isMultiple(of: 3) ? 1 : 2
        case .remembered:
            return 2
        default:
            return seed.isMultiple(of: 2) ? 2 : 3
        }
    }

    private static func stageBasedCheckIn(
        slot: String,
        persona: CompanionPersona,
        profileName: String,
        stage: RelationshipStage
    ) -> ProactiveMessageDraft {
        if persona.id == .zhidong {
            switch stage {
            case .firstMeet:
                return .text("我来看看你")
            case .remembered:
                return .text(addressed(profileName: profileName, text: "我在"))
            case .familiar:
                return .text("刚想到你")
            case .trustSeed:
                return .text("还好吗")
            case .dailyCompanion:
                return .text("我在这边")
            case .warmFlirt:
                return .text("有点想你")
            case .attachment:
                return .text("惦记你")
            case .intimateLover:
                return .text("抱一下")
            case .deepBond:
                return .text("习惯等你了")
            case .exclusiveZhiXia:
                return .text("你的\(persona.displayName)在")
            }
        }

        switch stage {
        case .firstMeet:
            return .text("我来看看你")
        case .remembered:
            return .text(addressed(profileName: profileName, text: "我在"))
        case .familiar:
            return .text("刚刚想到你")
        case .trustSeed:
            return .text("还好吗")
        case .dailyCompanion:
            return .text("我来啦")
        case .warmFlirt:
            return .text("想你了")
        case .attachment:
            return .text("有点惦记你")
        case .intimateLover:
            return .text("抱一下")
        case .deepBond:
            return .text("习惯想你了")
        case .exclusiveZhiXia:
            return .text("你的\(persona.displayName)来了")
        }
    }

    private static func memoryBasedCheckIn(
        profileName: String,
        persona: CompanionPersona,
        memory: RelationshipMemory,
        seed: Int
    ) -> ProactiveMessageDraft {
        if memory.firstFact(containing: ["压力", "上班", "工作", "学习", "考试", "项目"], in: .stress) != nil {
            return .text(persona.id == .zhidong ? "别硬撑" : "别硬撑哦")
        }

        if memory.firstFact(containing: ["睡眠", "失眠", "睡不着", "深夜"], in: .routine) != nil {
            return .text(persona.id == .zhidong ? "早点睡" : "早点睡呀")
        }

        if memory.firstFact(containing: ["害怕", "怕"], in: .fear) != nil {
            return .text(persona.id == .zhidong ? "我在这" : "我在这儿")
        }

        if let preferenceCheckIn = memory.proactivePreferenceCheckIn(persona: persona, seed: seed) {
            return .text(preferenceCheckIn)
        }

        if memory.firstFact(containing: ["喜欢"], in: .preference) != nil {
            return .text(persona.id == .zhidong ? "刚想到你喜欢的事" : "想起你喜欢的事了")
        }

        return .text(persona.id == .zhidong ? "在吗" : addressed(profileName: profileName, text: "在吗"))
    }

    private static func shouldAddressByName(seed: Int) -> Bool {
        seed.isMultiple(of: 2)
    }

    private static func addressed(profileName: String, text: String) -> String {
        profileName == "你" ? text : "\(profileName)，\(text)"
    }

    private static func slotOpening(slot: String, persona: CompanionPersona, seed: Int) -> String {
        if persona.id == .zhidong {
            switch slot {
            case "morning":
                return pick(["早。", "醒了吗", "起来了吗", "我在"], seed: seed)
            case "afternoon":
                return pick(["累了吗", "喝水。", "歇一会", "别硬撑"], seed: seed)
            default:
                return pick(["到家了吗", "我在。", "晚点也陪你", "别怕打扰我"], seed: seed)
            }
        }

        switch slot {
        case "morning":
            return pick(["早呀", "醒了吗", "起床没", "早安"], seed: seed)
        case "afternoon":
            return pick(["累了吗", "喝水没", "我来啦", "歇会儿"], seed: seed)
        default:
            return pick(["在吗", "想你了", "晚上好", "我还在"], seed: seed)
        }
    }

    private static func slotCareLine(slot: String, persona: CompanionPersona, seed: Int) -> String {
        if persona.id == .zhidong {
            switch slot {
            case "morning":
                return pick(["先吃点东西", "今天慢慢来", "别太赶"], seed: seed / 3 + 1)
            case "afternoon":
                return pick(["喝口水", "别硬撑", "肩膀放松点"], seed: seed / 3 + 1)
            default:
                return pick(["早点休息", "别自己扛", "我陪你一会儿"], seed: seed / 3 + 1)
            }
        }

        switch slot {
        case "morning":
            return pick(["先吃点东西", "今天慢慢来", "别太赶"], seed: seed / 3 + 1)
        case "afternoon":
            return pick(["喝口水", "别硬撑哦", "放松一下"], seed: seed / 3 + 1)
        default:
            return pick(["别熬太晚", "早点休息", "别自己扛"], seed: seed / 3 + 1)
        }
    }

    private static func slotFollowUp(slot: String, persona: CompanionPersona, seed: Int) -> String {
        if persona.id == .zhidong {
            switch slot {
            case "morning":
                return pick(["路上小心", "今天有我", "慢慢来"], seed: seed / 5 + 2)
            case "afternoon":
                return pick(["忙完说一声", "我等你", "喘口气"], seed: seed / 5 + 2)
            default:
                return pick(["晚点也在", "到家告诉我", "不用解释太多"], seed: seed / 5 + 2)
            }
        }

        switch slot {
        case "morning":
            return pick(["今天也陪你", "我在这儿", "出门小心"], seed: seed / 5 + 2)
        case "afternoon":
            return pick(["我陪你", "忙完了吗", "喘口气"], seed: seed / 5 + 2)
        default:
            return pick(["我陪你一会儿", "别怕打扰我", "今晚也在"], seed: seed / 5 + 2)
        }
    }

    private static func shouldIncludeSticker(stage: RelationshipStage, seed: Int) -> Bool {
        switch stage {
        case .firstMeet:
            return false
        case .remembered, .familiar:
            return seed.isMultiple(of: 4)
        default:
            return seed.isMultiple(of: 2)
        }
    }

    private static func stickerForSlot(slot: String, persona: CompanionPersona, seed: Int) -> ZhiXiaStickerID {
        if persona.id == .zhidong {
            switch slot {
            case "morning":
                return pick([.received, .flower, .sincere], seed: seed)
            case "afternoon":
                return pick([.areYouThere, .received, .sincere], seed: seed)
            default:
                return pick([.hug, .sincere, .received], seed: seed)
            }
        }

        switch slot {
        case "morning":
            return pick([.flower, .received, .shy], seed: seed)
        case "afternoon":
            return pick([.areYouThere, .flower, .laugh], seed: seed)
        default:
            return pick([.hug, .goodNight, .missYou], seed: seed)
        }
    }

    private static func pick<T>(_ values: [T], seed: Int) -> T {
        values[abs(seed) % values.count]
    }

    private static func rotatedUnique(_ values: [ProactiveMessageDraft], seed: Int) -> [ProactiveMessageDraft] {
        let uniqueValues = values.reduce(into: [ProactiveMessageDraft]()) { result, item in
            guard !result.contains(where: { $0.kind == item.kind && $0.text == item.text }) else { return }
            result.append(item)
        }
        guard !uniqueValues.isEmpty else { return [] }
        let offset = abs(seed) % uniqueValues.count
        return Array(uniqueValues[offset...]) + Array(uniqueValues[..<offset])
    }

    private static func seedValue(for date: Date, slot: String) -> Int {
        let day = DateFormatter.zhixiaProactiveDay.string(from: date)
        return abs("\(day).\(slot)".unicodeScalars.reduce(0) { partial, scalar in
            partial &* 31 &+ Int(scalar.value)
        })
    }

    private static func stableID(persona: CompanionPersona, kind: String, date: Date) -> String {
        let day = DateFormatter.zhixiaProactiveDay.string(from: date)
        return "\(persona.id.rawValue).\(kind).\(day)"
    }
}

private extension DateFormatter {
    static let zhixiaProactiveDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyyMMddHHmm"
        return formatter
    }()
}

private extension String {
    var normalizedForVoiceMatching: String {
        lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func containsAny(_ keywords: [String]) -> Bool {
        keywords.contains { localizedCaseInsensitiveContains($0) }
    }
}
