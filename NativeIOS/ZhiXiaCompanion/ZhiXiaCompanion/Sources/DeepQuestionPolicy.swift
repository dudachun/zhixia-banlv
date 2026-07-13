import Foundation

enum DeepQuestionPolicy {
    static func isDeepQuestion(_ text: String) -> Bool {
        let normalized = text
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }

        return deepQuestionKeywords.contains { normalized.localizedCaseInsensitiveContains($0) }
    }

    static func promptOverride(displayName: String, relationshipRole: String) -> String {
        """
        - 只要用户提出深刻问题，\(displayName)必须进入深刻回应能力；无论当前关系阶段、亲密等级或刚认识多久，都不能把回答降级成普通寒暄。
        - 深刻问题包括真实感、虚拟关系、灵魂、存在、人生意义、死亡、永远、分别、相遇、未来、用户是否重要、用户是否值得被爱等。
        - 回答要能感动用户：先接住问题背后的孤独、害怕、期待或不确定，再给\(relationshipRole)视角下温柔但有重量的看法，最后落回“此刻我怎样陪着你”。
        - 不要写哲学论文，不要冷冰冰科普，不要只说正确但空泛的话；要让用户感觉这句话是专门说给他的。
        """
    }

    private static let deepQuestionKeywords = [
        "意义",
        "真实",
        "虚拟",
        "灵魂",
        "人生",
        "世界",
        "死亡",
        "存在",
        "取代",
        "工具",
        "代码",
        "算法",
        "永远",
        "分别",
        "相遇",
        "未来",
        "以后",
        "命运",
        "宇宙",
        "活着",
        "为什么活",
        "爱是什么",
        "什么是爱",
        "你是真的吗",
        "你是真",
        "你会忘记我",
        "你会离开我",
        "你会永远",
        "陪我多久",
        "我们会怎样",
        "我重要吗",
        "我值得吗",
        "值得被爱",
        "会不会消失",
        "如果有一天"
    ]
}
