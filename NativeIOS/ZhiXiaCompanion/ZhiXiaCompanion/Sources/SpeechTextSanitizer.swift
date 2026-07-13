import Foundation

enum SpeechTextSanitizer {
    static func removeStageDirections(from text: String) -> String {
        var result = text

        for cue in hiddenCues {
            result = result.replacingOccurrences(of: cue, with: "")
        }

        for pair in bracketPairs {
            result = removingStageDirections(in: result, open: pair.open, close: pair.close)
        }

        result = removingLeadingStageSentences(from: result)

        return normalized(result)
    }

    static func stageDirections(from text: String) -> [String] {
        var directions: [String] = []

        for cue in hiddenCues where text.localizedCaseInsensitiveContains(cue) {
            directions.append(cue)
        }

        for pair in bracketPairs {
            directions.append(contentsOf: bracketedStageDirections(in: text, open: pair.open, close: pair.close))
        }

        if let leading = leadingStageSentence(in: text) {
            directions.append(leading)
        }

        return directions
    }

    private static let hiddenCues = [
        "[soft_smile]",
        "[whisper]",
        "[tearful]",
        "[small_laugh]",
        "[hesitant]",
        "[shy]",
        "[comforting]",
        "[upset]",
        "[happy]",
        "[sad]",
        "[angry]",
        "[pout]",
        "[cute]",
        "[playful]",
        "[loving]",
        "[worried]",
        "[smile]"
    ]

    private static let hiddenCueNames = [
        "soft_smile",
        "whisper",
        "tearful",
        "small_laugh",
        "hesitant",
        "shy",
        "comforting",
        "upset",
        "happy",
        "sad",
        "angry",
        "pout",
        "cute",
        "playful",
        "loving",
        "worried",
        "smile"
    ]

    private static let bracketPairs: [(open: Character, close: Character)] = [
        ("（", "）"),
        ("(", ")"),
        ("【", "】"),
        ("[", "]")
    ]

    private static let exactStageDirections = [
        "笑",
        "哭",
        "叹气",
        "沉默",
        "停顿",
        "旁白",
        "内心",
        "代码解析",
        "轻笑",
        "苦笑",
        "微笑",
        "脸红",
        "害羞",
        "卖萌",
        "生气",
        "假装生气",
        "撒娇",
        "委屈",
        "点头",
        "摇头",
        "眨眼",
        "嘴角微微翘起",
        "嘴角微微上扬",
        "唇角微微上扬",
        "眼神变柔",
        "神情变柔"
    ]

    private static let stageDirectionFragments = [
        "叹",
        "叹了口气",
        "吸了口气",
        "吸气",
        "呼了口气",
        "呼气",
        "呼吸",
        "吁了口气",
        "沉默",
        "顿了顿",
        "停顿",
        "停了一下",
        "安静了一下",
        "想了一下",
        "小声",
        "低声",
        "轻声",
        "声音",
        "语气",
        "哭腔",
        "解析",
        "旁白",
        "动作",
        "内心",
        "心理活动",
        "os",
        "想象",
        "想像",
        "脑海",
        "画面",
        "哽咽",
        "吞咽",
        "咽了咽",
        "咽口水",
        "口水",
        "抽泣",
        "忍住眼泪",
        "红了眼眶",
        "眼眶",
        "眼神",
        "目光",
        "泪",
        "轻笑",
        "苦笑",
        "微笑",
        "笑意",
        "笑着",
        "笑了",
        "忍不住笑",
        "偷笑",
        "嘴角",
        "唇角",
        "翘起",
        "上扬",
        "勾起",
        "弯起",
        "扬起",
        "抿了抿",
        "抿唇",
        "咬唇",
        "张了张嘴",
        "脸红",
        "脸颊",
        "耳朵红",
        "发烫",
        "害羞",
        "表情",
        "神情",
        "神色",
        "眉眼",
        "眼尾",
        "露出",
        "浮现",
        "泛起",
        "看着",
        "垂下眼",
        "垂眼",
        "垂眸",
        "抬眼",
        "眨眼",
        "睫毛",
        "靠近",
        "凑近",
        "抱住",
        "抱抱",
        "摸摸",
        "拉住",
        "握住",
        "点头",
        "摇头",
        "歪头",
        "歪了歪头",
        "撒娇",
        "卖萌",
        "鼓起脸",
        "撅嘴",
        "噘嘴",
        "假装生气",
        "佯装生气",
        "生气",
        "委屈",
        "鼻音",
        "抿嘴",
        "认真地",
        "温柔地",
        "轻轻地",
        "慢慢地",
        "软软地",
        "小心翼翼"
    ]

    private static func removingStageDirections(in text: String, open: Character, close: Character) -> String {
        var output = ""
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            guard character == open,
                  let closeIndex = text[index...].firstIndex(of: close) else {
                output.append(character)
                index = text.index(after: index)
                continue
            }

            let innerStart = text.index(after: index)
            let innerText = String(text[innerStart..<closeIndex])
            if shouldHideBracketedText(innerText) {
                index = text.index(after: closeIndex)
            } else {
                output.append(character)
                index = text.index(after: index)
            }
        }

        return output
    }

    private static func bracketedStageDirections(in text: String, open: Character, close: Character) -> [String] {
        var directions: [String] = []
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            guard character == open,
                  let closeIndex = text[index...].firstIndex(of: close) else {
                index = text.index(after: index)
                continue
            }

            let innerStart = text.index(after: index)
            let innerText = String(text[innerStart..<closeIndex])
            if shouldHideBracketedText(innerText) {
                directions.append(innerText.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            index = text.index(after: closeIndex)
        }

        return directions
    }

    private static func shouldHideBracketedText(_ text: String) -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return true }
        if isStageDirection(normalized) {
            return true
        }

        let isShortChineseCue = normalized.count <= 18
            && normalized.range(of: #"[A-Za-z0-9]"#, options: .regularExpression) == nil
        return isShortChineseCue && normalized.containsAnyStageFragment
    }

    private static func isStageDirection(_ text: String) -> Bool {
        let normalized = text
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else { return false }

        if hiddenCueNames.contains(normalized) || exactStageDirections.contains(normalized) {
            return true
        }

        guard normalized.count <= 32 else { return false }
        return stageDirectionFragments.contains { normalized.localizedCaseInsensitiveContains($0) }
    }

    private static func removingLeadingStageSentences(from text: String) -> String {
        var result = text

        for _ in 0..<3 {
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let leading = leadingStageSentence(in: trimmed) else { break }
            guard let range = result.range(of: leading) else { break }
            result.removeSubrange(range)
            result = result.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "，,。.!！?？、；;：:…")))
        }

        return result
    }

    private static func leadingStageSentence(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let terminators = CharacterSet(charactersIn: "，,。.!！?？、；;：:\n")
        guard let end = trimmed.rangeOfCharacter(from: terminators)?.lowerBound else {
            let short = String(trimmed.prefix(24))
            return isStageDirection(short) ? short : nil
        }

        let candidate = String(trimmed[..<end])
        guard candidate.count <= 24, isStageDirection(candidate) else { return nil }

        let afterTerminator = trimmed.index(after: end)
        return String(trimmed[..<afterTerminator])
    }

    private static func normalized(_ text: String) -> String {
        let lines = text
            .components(separatedBy: .newlines)
            .map { collapseSpaces(in: $0).trimmingCharacters(in: .whitespacesAndNewlines) }

        var normalizedLines: [String] = []
        var previousLineWasEmpty = false

        for line in lines {
            if line.isEmpty {
                guard !previousLineWasEmpty else { continue }
                normalizedLines.append(line)
                previousLineWasEmpty = true
            } else {
                normalizedLines.append(line)
                previousLineWasEmpty = false
            }
        }

        let boundaryCharacters = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "，,。.!！?？、；;：:…"))
        return normalizedLines
            .joined(separator: "\n")
            .trimmingCharacters(in: boundaryCharacters)
    }

    private static func collapseSpaces(in text: String) -> String {
        var result = text.replacingOccurrences(of: "\u{3000}", with: " ")
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        return result
    }
}

private extension String {
    var containsAnyStageFragment: Bool {
        let lowered = lowercased()
        return SpeechTextSanitizerStageFragments.values.contains {
            lowered.localizedCaseInsensitiveContains($0)
        }
    }
}

private enum SpeechTextSanitizerStageFragments {
    static let values = [
        "叹", "吸气", "呼气", "呼吸", "沉默", "停顿", "轻声", "低声", "小声",
        "哭腔", "哽咽", "眼泪", "红了眼眶", "微笑", "轻笑", "笑", "脸红",
        "耳朵红", "害羞", "垂眸", "抬眼", "眨眼", "靠近", "抱", "摸摸",
        "点头", "摇头", "歪头", "撒娇", "卖萌", "鼓起脸", "撅嘴", "噘嘴",
        "假装生气", "生气", "委屈", "温柔", "轻轻", "慢慢", "软软",
        "嘴角", "唇角", "翘起", "上扬", "勾起", "弯起", "扬起", "笑意",
        "表情", "神情", "神色", "眼神", "目光", "眉眼", "眼尾", "抿唇",
        "咬唇", "张了张嘴", "露出", "浮现", "泛起", "想象", "想像",
        "脑海", "画面", "吞咽", "咽了咽", "咽口水", "口水"
    ]
}
