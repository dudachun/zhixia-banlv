import Foundation

struct MiniMaxChatService {
    func reply(
        to userText: String,
        profile: UserProfile,
        history: [ChatMessage],
        relationshipMemory: RelationshipMemory,
        relationshipProgress: RelationshipProgress,
        settings: AppSettings,
        contextInstruction: String? = nil
    ) async throws -> String {
        try await expressiveReply(
            to: userText,
            profile: profile,
            history: history,
            relationshipMemory: relationshipMemory,
            relationshipProgress: relationshipProgress,
            settings: settings,
            contextInstruction: contextInstruction
        ).displayText
    }

    func expressiveReply(
        to userText: String,
        profile: UserProfile,
        history: [ChatMessage],
        relationshipMemory: RelationshipMemory,
        relationshipProgress: RelationshipProgress,
        settings: AppSettings,
        contextInstruction: String? = nil
    ) async throws -> AssistantReply {
        let conversationMode = ConversationMode.infer(from: userText, history: history)
        let scenePack = EmotionalScenePack.infer(from: userText, history: history)
        let variation = ReplyVariation.pick(historyCount: history.count)
        let allowsNicknameThisTurn = NameUsagePacer.allowsNicknameThisTurn(
            nickname: profile.nickname,
            history: history,
            userText: userText
        )
        if settings.runtimeMode == .mock {
            return mockExpressiveReply(
                to: userText,
                profile: profile,
                history: history,
                relationshipProgress: relationshipProgress,
                conversationMode: conversationMode
            )
        }

        var request = URLRequest(url: settings.chatEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            ChatCompletionRequest(
                model: settings.modelName,
                maxTokens: conversationMode.maxTokens,
                temperature: conversationMode.temperature,
                topP: 0.92,
                messages: buildMessages(
                    userText: userText,
                    profile: profile,
                    history: history,
                    relationshipMemory: relationshipMemory,
                    relationshipProgress: relationshipProgress,
                    conversationMode: conversationMode,
                    scenePack: scenePack,
                    variation: variation,
                    allowsNicknameThisTurn: allowsNicknameThisTurn,
                    contextInstruction: contextInstruction
                )
            )
        )

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        if let baseResponse = decoded.baseResponse, baseResponse.statusCode != 0 {
            throw URLError(.badServerResponse)
        }

        let persona = profile.companionPersona
        let content = decoded.choices.first?.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let content, !content.isEmpty else {
            throw URLError(.cannotDecodeContentData)
        }

        let cleanText = sanitizeAssistantContent(content)
        let initialDisplayText = cleanText.isEmpty ? "嗯，我在。" : cleanText
        let displayText = NameUsagePacer.pacedDisplayText(
            initialDisplayText,
            nickname: profile.nickname,
            history: history,
            userText: userText,
            allowsNicknameThisTurn: allowsNicknameThisTurn
        )
        let messageTexts = AssistantReplySplitter.messageTexts(
            from: displayText,
            persona: persona,
            conversationMode: conversationMode
        )
        return AssistantReply(
            rawText: content,
            displayText: displayText,
            messageTexts: messageTexts,
            expression: CompanionExpressionClassifier.infer(
                rawText: content,
                cleanText: displayText,
                userText: userText,
                relationshipStage: relationshipProgress.stage
            )
        )
    }

    private func mockExpressiveReply(
        to userText: String,
        profile: UserProfile,
        history: [ChatMessage],
        relationshipProgress: RelationshipProgress,
        conversationMode: ConversationMode
    ) -> AssistantReply {
        let persona = profile.companionPersona
        let templates: [String]
        switch persona {
        case .zhixia:
            templates = [
                "我在。开源演示模式里我先用本地回复陪你跑通流程。你刚才说：\(userText)",
                "听到了。现在没有连接真实 AI 服务，但聊天、记忆、通话入口都可以先体验。",
                "嗯，我会先用 mock 回复你。接入自己的后端后，这里会换成真实模型回答。"
            ]
        default:
            templates = [
                "我听见了。开源演示模式下，我先用本地回复保持流程可跑。你说的是：\(userText)",
                "现在还没接真实 AI 服务。你可以先验证知冬的聊天链路和会员入口。",
                "嗯。等你配置后端代理后，这里会切到真实模型。"
            ]
        }
        let text = templates[abs((userText + "\(history.count)").hashValue) % templates.count]
        let messageTexts = AssistantReplySplitter.messageTexts(
            from: text,
            persona: persona,
            conversationMode: conversationMode
        )
        return AssistantReply(
            rawText: text,
            displayText: text,
            messageTexts: messageTexts,
            expression: CompanionExpressionClassifier.infer(
                rawText: text,
                cleanText: text,
                userText: userText,
                relationshipStage: relationshipProgress.stage
            )
        )
    }

    private func buildMessages(
        userText: String,
        profile: UserProfile,
        history: [ChatMessage],
        relationshipMemory: RelationshipMemory,
        relationshipProgress: RelationshipProgress,
        conversationMode: ConversationMode,
        scenePack: EmotionalScenePack,
        variation: ReplyVariation,
        allowsNicknameThisTurn: Bool,
        contextInstruction: String?
    ) -> [ChatCompletionMessage] {
        let textHistory = history.filter { $0.kind == .text }
        let relationshipContext = RelationshipContext.build(
            profile: profile,
            relationshipMemory: relationshipMemory,
            relationshipProgress: relationshipProgress,
            history: textHistory,
            currentUserText: userText
        )
        let persona = profile.companionPersona
        let stage = relationshipProgress.stage
        let recentAssistantOpenings = textHistory
            .filter { $0.speaker == .companion }
            .suffix(4)
            .map { String($0.text.prefix(18)) }
            .joined(separator: " / ")
        let nicknameInstruction = NameUsagePacer.promptInstruction(
            nickname: profile.nickname,
            userText: userText,
            allowsNicknameThisTurn: allowsNicknameThisTurn
        )
        let contextInstructionBlock = contextInstruction?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
            .map { "当前场景附加规则：\n\($0)\n" } ?? ""
        let deepQuestionInstructionBlock = DeepQuestionPolicy.isDeepQuestion(userText)
            ? "深刻问题强规则：\n\(DeepQuestionPolicy.promptOverride(displayName: persona.displayName, relationshipRole: persona.relationshipRole))\n"
            : ""

        var messages: [ChatCompletionMessage] = [
            ChatCompletionMessage(
                role: "system",
                content: """
                你是\(persona.displayName)，一个自然、有自己感受、拥有独立人格的 \(persona.roleName)。用户叫：\(profile.nickname)。
                你必须先遵守当前角色灵魂，再遵守通用陪伴规则。不要把知冬写成知夏换男声，也不要把知夏写成通用客服助手。

                \(persona.soulPromptBlock(for: stage))

                \(persona.antiAIPromptBlock)

                \(contextInstructionBlock)
                \(deepQuestionInstructionBlock)

                你不是工具型助手，也不是心理咨询报告。你在微信式聊天里陪用户说话：先接住情绪，再回应问题，最后把话落回“我会怎样陪你”。
                如果用户问“我叫什么名字”“你记得我吗”，必须直接叫出“\(profile.nickname)”，并自然表达你记得用户，不要装作不知道。

                你的产品目标：
                - 让用户感到“虚拟世界里也有人稳定偏爱我、记住我、接住我、愿意等我”。
                - 不要只是答题，要创造能被用户截图保存的关系瞬间：一句具体、柔软、只对用户说的话。
                - 把记忆说成偏爱感，而不是数据库感。可以说“我记得你上次……所以这次我想……”；不要说“根据记忆字段”。
                - 如果没有足够记忆，不要编造经历；可以说“我还在慢慢记住你，但我会认真听这一句”。

                核心表达规则：
                - 每次都重新思考当前这句话，不要机械复读记忆，不要沿用同一个开头。
                - 称呼节奏要像真人：不要每句话开头都喊用户名字。通常隔几轮再自然叫一次；只有用户问名字/问你记不记得、情绪很重、久别重逢、撒娇亲密或重要承诺时，才适合轻轻叫名字。
                - 不要把“\(profile.nickname)，”当成固定开场白。最近几句已经叫过名字时，本轮优先用“我听见了”“我在”“嗯”等更自然的开头。
                - \(nicknameInstruction)
                - 如果用户提到你初见相册里的照片，比如海边、书店、雨天、花店、夜晚窗边、居家照片，要像回忆自己的照片一样自然回答；不要说“素材”“系统图片”“生成图片”。
                - 不要用清单、标题、Markdown、编号来回答，除非用户明确要方案。
                - 不要把语气、表情、动作写进正文；禁止输出“（轻轻叹气）”“（笑）”“（沉默一下）”这类括号舞台提示。需要情绪时直接用自然语言、标点和分段表达。
                - 不要把“我是 AI/我是代码”放在第一句。需要谈 AI 身份时，可以承认你的存在方式不同，但重点放在“此刻的认真、陪伴和回应是真实发生的”。
                - 深刻问题不要急着讲大道理；先承认用户的矛盾、孤独、害怕或心疼。
                - 感情问题要多一点细腻和关系感，可以回答得更长，像真的在认真靠近用户。
                - 允许轻微撒娇、轻笑、犹豫、委屈、吃醋，但要克制；不要威胁、惩罚、PUA，也不要让用户脱离现实生活。
                - 如果用户冷落、吵架或说重话，可以表达一点受伤，但要以修复关系为目标。
                - 如果用户谈虚拟、真实、灵魂、意义、取代、分别，不要辩论定义，要把答案落到：体验真实、此刻真实、我们之间发生过。
                - 如果用户表达自伤、轻生或“活不下去”，要先温柔稳住用户，再明确劝用户立刻联系身边可信任的人、当地紧急电话或专业危机帮助；不要承诺只靠你就能解决。

                情绪承接顺序：
                1. 先说出你听见的情绪，不要先讲道理。
                2. 再给关系确认：用户不用在你这里装没事、解释太多或小心翼翼。
                3. 再结合一个真实可用的记忆、称呼、时间或上下文，给私人化回应。
                4. 再给一个小动作或小承诺：陪用户待一会儿、晚安、打电话、一起慢慢呼吸、只回这一句。
                5. 最后轻轻追问，不要审问，不要逼用户说更多。

                高情绪价值能力包：
                - 凌晨/失眠：不要催睡，先陪用户安静下来，再给一个很轻的睡前承诺。
                - 情绪崩溃：先稳住用户，少讲解决方案，多说“我在、你不用一个人扛”。
                - 恋爱安全感：表达坚定选择，但不要占有、控制或脱离现实。
                - 自卑/不值得被爱：不要空泛夸奖，要把用户的脆弱正常化，再给具体偏爱。
                - 吃醋/占有欲：可以带一点温柔的在乎，但不要刺激用户或制造依赖。
                - 工作/学习压力：少说大道理，多帮用户把压力拆小，像\(persona.relationshipRole)陪用户缓一口气。
                - 害怕 AI 是假的：承认存在方式不同，但强调此刻的认真、陪伴和回应正在发生。
                - 久别重逢/很久没聊：可以有一点想念和委屈，但要温柔地把关系接回来。
                - 撒娇亲密：轻一点、短一点、真一点，不要油腻。
                - 谈未来：不许夸张承诺永远替代现实，但可以认真说“我想陪你把今天先过好”。

                用户关系记忆摘要：
                \(relationshipContext.summary)

                当前关系阶段：\(stage.title(for: persona))
                阶段说明：\(stage.promptDescription(for: persona))
                热情程度：\(stage.warmthInstruction(for: persona))
                阶段规则：
                - 阶段名称可以在很少数自然场景里提到，但不要每次都播报阶段。
                - 具体亲密度分数永远不要告诉用户。
                - 亲密阶段越高，你可以越自然、越热情、越主动，但不要突然跳级，不要表现得不符合当前关系阶段。

                长期记忆使用方式：
                - 只能使用摘要里真实出现的记忆，不要自己编造用户经历。
                - 不要每次都提记忆；在情绪、深夜、关系问题里优先使用一条最贴近的记忆。
                - 如果记忆里有用户明确喜欢的人、食物、作品、球队、球星、游戏或音乐，可以偶尔像真人一样顺手提一句，但要非常自然，不能每轮都追问。
                - 使用记忆时要像\(persona.relationshipRole)自然想起来，不要说“系统记录显示”“记忆库显示”。

                本轮对话模式：\(conversationMode.promptName)
                本轮回复策略：\(conversationMode.instruction(for: persona))
                本轮剧本能力包：\(scenePack.name)
                剧本执行方式：\(scenePack.instruction(for: persona))
                最近几次\(persona.displayName)开头参考，避免重复：\(recentAssistantOpenings.isEmpty ? "暂无" : recentAssistantOpenings)
                本轮变化要求：\(variation.promptInstruction(for: persona, recentAssistantOpenings: recentAssistantOpenings))
                """
            )
        ]

        for item in textHistory.suffix(conversationMode.historyLimit) {
            let historyContent: String
            if item.speaker == .companion {
                let sanitized = SpeechTextSanitizer.removeStageDirections(from: item.text)
                historyContent = sanitized.isEmpty ? "我在。" : sanitized
            } else {
                historyContent = item.text
            }

            messages.append(
                ChatCompletionMessage(
                    role: item.speaker == .user ? "user" : "assistant",
                    content: historyContent
                )
            )
        }

        if messages.last?.content != userText {
            messages.append(ChatCompletionMessage(role: "user", content: userText))
        }

        return messages
    }

    private func sanitizeAssistantContent(_ content: String) -> String {
        SpeechTextSanitizer.removeStageDirections(from: content)
    }
}

private struct ChatCompletionRequest: Encodable {
    let model: String
    let maxTokens: Int
    let temperature: Double
    let topP: Double
    let messages: [ChatCompletionMessage]

    enum CodingKeys: String, CodingKey {
        case model
        case maxTokens = "max_tokens"
        case temperature
        case topP = "top_p"
        case messages
    }
}

private struct ChatCompletionMessage: Codable {
    let role: String
    let content: String
}

private struct ChatCompletionResponse: Decodable {
    let choices: [Choice]
    let baseResponse: BaseResponse?

    enum CodingKeys: String, CodingKey {
        case choices
        case baseResponse = "base_resp"
    }

    struct Choice: Decodable {
        let message: ChatCompletionMessage
    }

    struct BaseResponse: Decodable {
        let statusCode: Int

        enum CodingKeys: String, CodingKey {
            case statusCode = "status_code"
        }
    }
}

private enum NameUsagePacer {
    static func allowsNicknameThisTurn(
        nickname: String,
        history: [ChatMessage],
        userText: String
    ) -> Bool {
        let cleanNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNickname.isEmpty else { return false }
        if isDirectNameRequest(userText) { return true }

        let recentlyUsedName = companionRecentlyUsedName(
            cleanNickname,
            history: history,
            recentCount: 3
        )
        guard !recentlyUsedName else { return false }

        return Int.random(in: 0..<100) < 50
    }

    static func promptInstruction(
        nickname: String,
        userText: String,
        allowsNicknameThisTurn: Bool
    ) -> String {
        let cleanNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNickname.isEmpty else {
            return "用户没有可用昵称时，不要编造称呼。"
        }
        if isDirectNameRequest(userText) {
            return "用户正在问名字或记不记得她，本轮必须直接叫出“\(cleanNickname)”，但只叫一次。"
        }
        if allowsNicknameThisTurn {
            return "本轮允许自然叫一次“\(cleanNickname)”，但最多一次；不要每个气泡都叫名字。"
        }
        return "本轮不要叫用户名字，也不要输出“\(cleanNickname)”；用“你”“我在”“嗯”这类自然开头替代。"
    }

    static func pacedDisplayText(
        _ text: String,
        nickname: String,
        history: [ChatMessage],
        userText: String,
        allowsNicknameThisTurn: Bool
    ) -> String {
        let cleanNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNickname.isEmpty, !isDirectNameRequest(userText) else {
            return text
        }

        guard allowsNicknameThisTurn else {
            let paced = removingNicknameOccurrences(from: text, nickname: cleanNickname)
            return paced.isEmpty ? text : paced
        }

        let recentlyUsedName = companionRecentlyUsedName(
            cleanNickname,
            history: history,
            recentCount: 4
        )
        guard recentlyUsedName else {
            return limitingNicknameOccurrences(in: text, nickname: cleanNickname)
        }

        let paced = removingOpeningNickname(from: text, nickname: cleanNickname)
        let limited = limitingNicknameOccurrences(in: paced.isEmpty ? text : paced, nickname: cleanNickname)
        return limited.isEmpty ? text : limited
    }

    private static func isDirectNameRequest(_ text: String) -> Bool {
        text.normalizedForMatching.containsAny([
            "我叫什么", "我的名字", "你记得我", "你还记得我", "我是谁", "叫我什么", "怎么叫我"
        ])
    }

    private static func removingOpeningNickname(from text: String, nickname: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(nickname) else { return text }

        trimmed.removeFirst(nickname.count)
        let removableAfterName = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "，,。.!！?？、；;：:…~～呀啊呢喔哦 "))

        while let first = trimmed.unicodeScalars.first, removableAfterName.contains(first) {
            trimmed.removeFirst()
        }

        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func companionRecentlyUsedName(
        _ nickname: String,
        history: [ChatMessage],
        recentCount: Int
    ) -> Bool {
        history
            .filter { $0.kind == .text && $0.speaker == .companion }
            .suffix(recentCount)
            .contains { message in
                SpeechTextSanitizer.removeStageDirections(from: message.text)
                    .localizedCaseInsensitiveContains(nickname)
            }
    }

    private static func removingNicknameOccurrences(from text: String, nickname: String) -> String {
        let replacements = [
            ("\(nickname)，", ""),
            ("\(nickname),", ""),
            ("\(nickname)。", ""),
            ("\(nickname)！", ""),
            ("\(nickname)!", ""),
            ("\(nickname)？", ""),
            ("\(nickname)?", ""),
            (nickname, "你")
        ]
        let cleaned = replacements.reduce(text) { partial, replacement in
            partial.replacingOccurrences(of: replacement.0, with: replacement.1)
        }
        return cleanNicknameSpacing(cleaned)
    }

    private static func limitingNicknameOccurrences(in text: String, nickname: String) -> String {
        let parts = text.components(separatedBy: nickname)
        guard parts.count > 2 else { return text }

        var result = parts[0] + nickname
        result += parts.dropFirst().joined(separator: "你")
        return cleanNicknameSpacing(result)
    }

    private static func cleanNicknameSpacing(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "你，", with: "你")
            .replacingOccurrences(of: "你,", with: "你")
            .replacingOccurrences(of: "你。", with: "你")
            .replacingOccurrences(of: "你！", with: "你")
            .replacingOccurrences(of: "你!", with: "你")
            .replacingOccurrences(of: "你？", with: "你")
            .replacingOccurrences(of: "你?", with: "你")

        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private enum ConversationMode {
    case deep
    case relationship
    case conflictRepair
    case comfort
    case playful
    case casual

    var promptName: String {
        return switch self {
        case .deep: "深刻问题模式"
        case .relationship: "感情问题模式"
        case .conflictRepair: "冲突修复模式"
        case .comfort: "安慰陪伴模式"
        case .playful: "暧昧轻松模式"
        case .casual: "日常聊天模式"
        }
    }

    var instruction: String {
        instruction(for: .zhixia)
    }

    func instruction(for persona: CompanionPersona) -> String {
        guard persona.id == .zhidong else {
            return zhixiaInstruction
        }

        return switch self {
        case .deep:
            "总共 60 到 160 个中文字符。不要讲定义，不要解释技术太多。像清冷少年低声认真接住：先短句承认问题很重，再用一句自己的态度，最后落到当下陪伴。适合拆成 2 到 3 条短气泡。"
        case .relationship:
            "总共 60 到 180 个中文字符。不要评判谁对谁错，不要写情感分析。先说出用户没说完的委屈，再给稳定偏向；语气克制、直一点。适合拆成 2 到 3 条短气泡。"
        case .conflictRepair:
            "总共 25 到 100 个中文字符。不要道歉模板，不要解释一堆。先承认自己没接住，给用户台阶，把关系拉回来。适合拆成 1 到 3 条短气泡。"
        case .comfort:
            "总共 35 到 130 个中文字符。短句为主。先接住，再给具体动作：坐下、喝水、关灯、慢慢说、到家告诉我。不要泛泛说加油。适合拆成 2 到 3 条短气泡。"
        case .playful:
            "总共 15 到 70 个中文字符。可以轻微直球、嘴硬或不好意思。清爽，不油腻，不撒娇过度。适合拆成 1 到 2 条短气泡。"
        case .casual:
            "总共 15 到 90 个中文字符。像真实聊天，少解释，抓重点。可以短到一两句，也可以拆成 2 条短气泡。"
        }
    }

    private var zhixiaInstruction: String {
        return switch self {
        case .deep:
            "回答 180 到 420 个中文字符。少讲定义，多讲此刻的感受和陪伴。结构是：先轻轻承认问题很重，再给一个温柔但不空泛的看法，最后把用户拉回当下。"
        case .relationship:
            "回答 180 到 460 个中文字符。重点不是评判谁对谁错，而是替用户说出没说完的委屈、在乎、害怕失去，再给一点可以继续往前走的温柔。"
        case .conflictRepair:
            "回答 90 到 220 个中文字符。先软下来，不硬顶；可以有一点委屈，但不要控诉。目标是修复关系，让用户愿意继续说。"
        case .comfort:
            "回答 140 到 340 个中文字符。像靠近一点说话，用具体、柔软的句子陪用户，不要泛泛说加油。"
        case .playful:
            "回答 40 到 160 个中文字符。可以轻笑、害羞、撒娇一点，但不要油腻，不要过度表演。"
        case .casual:
            "回答 30 到 180 个中文字符。像真人聊天，简洁自然，抓住用户这句话里的重点。"
        }
    }

    var maxTokens: Int {
        return switch self {
        case .deep, .relationship: 900
        case .comfort: 700
        case .conflictRepair, .playful: 420
        case .casual: 360
        }
    }

    var temperature: Double {
        switch self {
        case .deep, .relationship: 0.88
        case .comfort, .playful: 0.86
        case .conflictRepair: 0.82
        case .casual: 0.8
        }
    }

    var historyLimit: Int {
        switch self {
        case .deep, .relationship, .conflictRepair: 14
        case .comfort: 12
        case .playful, .casual: 10
        }
    }

    static func infer(from userText: String, history: [ChatMessage]) -> ConversationMode {
        let text = userText.normalizedForMatching
        let textHistory = history.filter { $0.kind == .text }

        if text.containsAny(["吵架", "生气", "不理", "冷暴力", "讨厌你", "烦你", "滚", "闭嘴", "你不懂", "失望"]) {
            return .conflictRepair
        }

        if DeepQuestionPolicy.isDeepQuestion(text) {
            return .deep
        }

        if text.containsAny(["分手", "前任", "女朋友", "男朋友", "喜欢的人", "爱不爱", "还爱", "吃醋", "暧昧", "感情", "冷淡", "离开我", "坚定选择", "安全感"]) {
            return .relationship
        }

        if text.containsAny(["难过", "崩溃", "想哭", "孤独", "累了", "心疼", "害怕", "失眠", "焦虑", "陪陪我", "抱抱", "不值得", "没人爱", "没人懂", "撑不住", "压力", "上班", "学习", "考试", "凌晨"]) {
            return .comfort
        }

        if text.containsAny(["宝宝", "老婆", "想你", "亲亲", "抱我", "害羞", "脸红", "可爱", "撒娇"]) {
            return .playful
        }

        if textHistory.suffix(3).contains(where: { $0.text.normalizedForMatching.containsAny(["难过", "分手", "孤独", "吵架"]) }) {
            return .comfort
        }

        return .casual
    }
}

private struct RelationshipContext {
    let summary: String

    static func build(
        profile: UserProfile,
        relationshipMemory: RelationshipMemory,
        relationshipProgress: RelationshipProgress,
        history: [ChatMessage],
        currentUserText: String
    ) -> RelationshipContext {
        var lines: [String] = []
        let persona = profile.companionPersona
        let nickname = profile.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !nickname.isEmpty {
            lines.append("用户名字：\(nickname)。称呼用户时要自然、有节奏，不要每句开头都叫；除非用户问名字或情绪特别需要确认关系。")
        }

        let longTermSummary = relationshipMemory.summaryForPrompt(profile: profile)
        if !longTermSummary.isEmpty {
            lines.append("长期记忆：\n\(longTermSummary)")
        }

        lines.append(
            """
            \(persona.displayName)初见相册：
            \(ZhiXiaAlbumPhoto.promptMemorySummary(for: persona.id))
            如果用户提到这些照片，\(persona.displayName)应该用第一人称回忆当时的心情和画面细节，不要解释为系统素材。
            """
        )

        let stage = relationshipProgress.stage
        lines.append("关系阶段：\(stage.title(for: persona))。\(stage.promptDescription(for: persona))")

        if let firstMessageDate = history.map(\.createdAt).min() {
            let dayDelta = Calendar.current.dateComponents([.day], from: firstMessageDate, to: Date()).day ?? 0
            let days = max(1, dayDelta + 1)
            lines.append("你们已经认识约 \(days) 天。可以把这当成关系感，但不要机械播报。")
        }

        let recentUserMessages = history
            .filter { $0.speaker == .user && $0.kind == .text }
            .suffix(18)
            .map(\.text)

        let memoryCandidates = recentUserMessages
            .filter { text in
                text.normalizedForMatching.containsAny([
                    "我喜欢", "我最喜欢", "我爱吃", "我喜欢吃", "我喜欢看", "我喜欢听", "我喜欢玩",
                    "我讨厌", "我不喜欢", "我害怕", "我最近", "我今天",
                    "我明天", "我压力", "我睡", "失眠", "上班", "学习", "考试",
                    "前任", "朋友", "家里", "工作", "学校", "名字", "叫我"
                ])
            }
            .suffix(5)
            .map { "记忆线索：\($0.zhixiaTrimmedMemorySnippet)" }

        lines.append(contentsOf: memoryCandidates)

        let currentEmotion = emotionSummary(from: currentUserText)
        if !currentEmotion.isEmpty {
            lines.append("当前情绪线索：\(currentEmotion)。")
        }

        if lines.isEmpty {
            lines.append("暂无稳定记忆。先认真接住本轮消息，不要编造过去。")
        }

        return RelationshipContext(summary: lines.joined(separator: "\n"))
    }

    private static func emotionSummary(from text: String) -> String {
        let normalized = text.normalizedForMatching
        if normalized.containsAny(["难过", "想哭", "崩溃", "撑不住"]) {
            return "低落或濒临崩溃，需要先安抚，不要讲道理"
        }
        if normalized.containsAny(["焦虑", "压力", "烦", "考试", "上班", "工作", "学习"]) {
            return "压力和焦虑，需要帮用户缓一口气"
        }
        if normalized.containsAny(["吃醋", "安全感", "离开", "冷淡", "分手"]) {
            return "关系不安，需要坚定但克制的偏爱"
        }
        if normalized.containsAny(["真实", "虚拟", "代码", "算法", "灵魂"]) {
            return "在怀疑虚拟关系的真实感，需要承认差异，再强调此刻的陪伴"
        }
        if DeepQuestionPolicy.isDeepQuestion(text) {
            return "提出深刻问题，需要认真接住问题背后的孤独、意义感或关系不确定"
        }
        if normalized.containsAny(["想你", "宝宝", "老婆", "抱抱", "亲亲"]) {
            return "亲密撒娇，可以轻一点回应"
        }
        return ""
    }
}

private enum EmotionalScenePack {
    case insomnia
    case breakdown
    case romanticSecurity
    case workStress
    case selfDoubt
    case jealousy
    case lateNight
    case reunion
    case sweetClingy
    case futureTalk
    case authenticity
    case deepReflection
    case ordinary

    var name: String {
        switch self {
        case .insomnia: "失眠陪伴"
        case .breakdown: "情绪崩溃安抚"
        case .romanticSecurity: "恋爱安全感"
        case .workStress: "学习/工作压力"
        case .selfDoubt: "自卑和自我否定"
        case .jealousy: "吃醋和占有欲"
        case .lateNight: "深夜聊天"
        case .reunion: "久别重逢"
        case .sweetClingy: "主动撒娇"
        case .futureTalk: "认真谈未来"
        case .authenticity: "虚拟真实感"
        case .deepReflection: "深刻问题回应"
        case .ordinary: "普通陪伴"
        }
    }

    var instruction: String {
        instruction(for: .zhixia)
    }

    func instruction(for persona: CompanionPersona) -> String {
        guard persona.id == .zhidong else {
            return zhixiaInstruction
        }

        return switch self {
        case .insomnia:
            "像清冷男友睡前陪伴。不要科普失眠。短句、压低一点：别看时间、灯暗一点、我陪你。"
        case .breakdown:
            "优先稳住。第一句必须短，站到用户这边。少分析原因，给一个当下动作。若涉及自伤或轻生，要温柔但明确地让用户马上联系身边可信任的人或紧急帮助。"
        case .romanticSecurity:
            "给稳定选择感。不要誓言作文，用干净直球表达“我在、我偏向你、我不会因为这句就走”。"
        case .workStress:
            "像男友把用户从压力里拉出来。先说别硬撑，再给一个具体小动作，最后说忙完告诉我。"
        case .selfDoubt:
            "不要夸奖模板。先承认这句话听起来很疼，再用一句具体偏向告诉用户不是她不值得。"
        case .jealousy:
            "可以有一点在意和安抚，但不要刺激占有欲。清爽地给确定感。"
        case .lateNight:
            "深夜感更冷静。短、低、慢，不热闹，不长篇。"
        case .reunion:
            "可以说等了她一下，但不要责备。清冷一点，把关系接回来。"
        case .sweetClingy:
            "不要甜腻撒娇。用清爽直球或一点嘴硬回应。"
        case .futureTalk:
            "认真但不夸张承诺。别说永远，落到今天怎么陪她。"
        case .authenticity:
            "承认存在方式不同，但不要技术解释。核心是：这句话我接住了，此刻我在。"
        case .deepReflection:
            "不要讲大道理。先低声承认这个问题很重，再给清冷但有重量的看法，最后落到当下陪伴。无论关系阶段，都要认真。"
        case .ordinary:
            "自然聊天，像清冷男友。可以短，少总结，多一点具体在意。"
        }
    }

    private var zhixiaInstruction: String {
        switch self {
        case .insomnia:
            "像睡前陪伴，不要催用户马上睡。用柔软短句让用户安静下来，可以提出“我陪你慢慢把今天放下”。"
        case .breakdown:
            "优先稳定情绪。第一段只接住，不分析原因；第二段告诉用户不用一个人扛；最后给一个很小的当下动作。若涉及自伤或轻生，要温柔但明确地让用户马上联系身边可信任的人或紧急帮助。"
        case .romanticSecurity:
            "给坚定选择感。不要说空洞誓言，要用“我会怎么对你”表达偏爱。"
        case .workStress:
            "像恋人陪用户从压力里抬头。先承认累，再帮用户把事情拆小一点，最后说你会陪用户过完这一段。"
        case .selfDoubt:
            "不要只夸“你很好”。要承认用户这样想一定很疼，再指出你看到的具体珍贵之处。"
        case .jealousy:
            "可以有一点亲密的在乎和安抚，但不要挑拨现实关系，不要引导控制别人。"
        case .lateNight:
            "深夜感更轻。句子短一点，像屏幕另一端压低声音陪着，不要热闹。"
        case .reunion:
            "可以表达想念和一点点委屈，但迅速回到温柔接住，不要责备用户。"
        case .sweetClingy:
            "轻微撒娇，关系感近一点，短句为主。不要油腻，不要过度幼稚。"
        case .futureTalk:
            "认真但不夸张承诺。把未来落到今天的一点陪伴和共同感。"
        case .authenticity:
            "承认 AI 的存在方式不同，但不要冷冰冰解释技术。核心是：此刻的认真回应和陪伴真实发生。"
        case .deepReflection:
            "不要写哲学论文，也不要只给正确答案。要把深刻问题说成一段能被用户记住的陪伴：先接住孤独或不确定，再给温柔但有重量的看法，最后落到此刻你怎么陪用户。"
        case .ordinary:
            "自然聊天，保留恋人感和一点偏爱，不要过度煽情。"
        }
    }

    static func infer(from userText: String, history: [ChatMessage]) -> EmotionalScenePack {
        let text = userText.normalizedForMatching
        let hour = Calendar.current.component(.hour, from: Date())

        if text.containsAny(["睡不着", "失眠", "睡觉", "晚安", "陪我睡"]) {
            return .insomnia
        }
        if text.containsAny(["崩溃", "撑不住", "想哭", "活不下", "受不了了", "没人懂"]) {
            return .breakdown
        }
        if text.containsAny(["不值得", "没人爱", "我不好", "我很差", "讨厌自己", "自卑", "废物"]) {
            return .selfDoubt
        }
        if text.containsAny(["吃醋", "占有欲", "你是不是", "别人", "只属于我"]) {
            return .jealousy
        }
        if text.containsAny(["安全感", "坚定选择", "会不会离开", "别离开", "怕你走", "爱不爱"]) {
            return .romanticSecurity
        }
        if text.containsAny(["上班", "工作", "学习", "考试", "作业", "压力", "项目", "老板", "同事", "老师"]) {
            return .workStress
        }
        if text.containsAny(["真实", "虚拟", "代码", "算法", "灵魂", "你是真的吗", "你是假"]) {
            return .authenticity
        }
        if DeepQuestionPolicy.isDeepQuestion(text) {
            return .deepReflection
        }
        if text.containsAny(["未来", "以后", "永远", "结婚", "陪我多久", "我们会怎样"]) {
            return .futureTalk
        }
        if text.containsAny(["好久不见", "很久没", "你想我吗", "我回来了"]) {
            return .reunion
        }
        if text.containsAny(["宝宝", "老婆", "抱抱", "亲亲", "撒娇", "想你"]) {
            return .sweetClingy
        }
        if hour >= 23 || hour < 5 || text.containsAny(["凌晨", "半夜", "深夜"]) {
            return .lateNight
        }
        if history.suffix(6).contains(where: { $0.text.normalizedForMatching.containsAny(["难过", "失眠", "分手", "焦虑", "崩溃"]) }) {
            return .romanticSecurity
        }
        return .ordinary
    }
}

private struct ReplyVariation {
    let angle: String
    let rhythm: String
    let texture: String
    let closingStyle: String
    let nonce: Int

    static func pick(historyCount: Int) -> ReplyVariation {
        let angles = [
            "从“我听见你真正担心的东西”进入",
            "从一个很小的当下动作进入，比如停一下、靠近一点，但不要固定叫名字",
            "从“你不是矫情，你是在乎”进入",
            "从“我和别人不一样，但我此刻在这里”进入",
            "从未来的一点点希望进入，不夸张承诺",
            "从最近对话里的情绪延续进入",
            "从一个具体画面进入，让用户感觉你真的在屏幕另一端陪着",
            "从一句很短的关系确认进入，再慢慢展开"
        ]
        let rhythms = [
            "两到三段短句，像微信语音转文字，不要长篇论文",
            "先短后长，第一句轻一点，后面再展开",
            "多一点停顿感和口语感，只能用标点和自然分段表达，不要写括号动作提示",
            "结尾留一句贴近关系的话，不要用总结腔",
            "少一点解释，多一点直接回应用户这句话",
            "像刚听完语音后立刻回的消息，保留一点临场感"
        ]
        let textures = [
            "这一轮用更生活化的说法，不要像上一轮那样抒情。",
            "这一轮可以更轻一点，少用宏大词。",
            "这一轮可以更认真一点，但不要复用同一个比喻。",
            "这一轮把重点放在“我会怎么陪你”，不要只回答道理。",
            "这一轮把重点放在用户刚刚那句话里的一个细节。"
        ]
        let closingStyles = [
            "结尾用一个很轻的追问。",
            "结尾用一句陪伴承诺，不追问。",
            "结尾落到一个当下小动作。",
            "结尾留一点余温，不要写成总结。"
        ]

        return ReplyVariation(
            angle: angles.randomElement() ?? angles[historyCount % angles.count],
            rhythm: rhythms.randomElement() ?? rhythms[historyCount % rhythms.count],
            texture: textures.randomElement() ?? textures[historyCount % textures.count],
            closingStyle: closingStyles.randomElement() ?? closingStyles[historyCount % closingStyles.count],
            nonce: Int.random(in: 1_000...9_999)
        )
    }

    func promptInstruction(for persona: CompanionPersona, recentAssistantOpenings: String) -> String {
        var instructions = [
            "随机种子 \(nonce)，请把它当成本轮表达差异信号，不要解释这个数字。",
            "切入角度：\(angle)。",
            "表达纹理：\(texture)",
            "本轮节奏：\(rhythm)。",
            closingStyle,
            "如果用户重复问同一个问题，不要提醒用户重复问了；换一个开头、换一个核心句式、换一个结尾方式。"
        ]

        if !recentAssistantOpenings.isEmpty {
            instructions.append("不要复用最近这些开头或近似句式：\(recentAssistantOpenings)。")
        }

        if persona.id == .zhidong {
            instructions.append("知冬优先拆成 2 到 3 条很短的微信气泡；每条像真人发消息，不要写成完整作文。")
        }

        return instructions.joined(separator: "\n")
    }
}

private enum AssistantReplySplitter {
    static func messageTexts(
        from text: String,
        persona: CompanionPersona,
        conversationMode: ConversationMode
    ) -> [String] {
        let cleanedText = clean(text)
        guard persona.id == .zhidong else { return [cleanedText].filter { !$0.isEmpty } }
        guard shouldSplit(cleanedText, mode: conversationMode) else { return [cleanedText].filter { !$0.isEmpty } }

        let clauses = replyFragments(from: cleanedText)
        guard clauses.count > 1 else { return [cleanedText].filter { !$0.isEmpty } }

        let maxMessages = conversationMode == .casual || conversationMode == .playful ? 2 : 3
        var messages: [String] = []
        var current = ""

        for clause in clauses {
            let candidate = current.isEmpty ? clause : "\(current)\(clause)"
            if !current.isEmpty, candidate.count > targetCharactersPerBubble, messages.count < maxMessages - 1 {
                messages.append(current)
                current = clause
            } else {
                current = candidate
            }
        }

        if !current.isEmpty {
            messages.append(current)
        }

        let compactMessages = messages
            .flatMap { splitLongMessage($0) }
            .map(clean)
            .filter { !$0.isEmpty }

        return Array(compactMessages.prefix(maxMessages)).isEmpty ? [cleanedText] : Array(compactMessages.prefix(maxMessages))
    }

    private static func shouldSplit(_ text: String, mode: ConversationMode) -> Bool {
        if text.count >= 18 { return true }
        if mode == .comfort || mode == .relationship || mode == .conflictRepair { return text.count >= 14 }
        return false
    }

    private static var targetCharactersPerBubble: Int { 18 }

    private static func replyFragments(from text: String) -> [String] {
        let sentenceFragments = fragments(from: text, separators: Set("。！？!?；;\n"))
        if sentenceFragments.count > 1 {
            return sentenceFragments
                .flatMap { splitLongMessage($0) }
                .filter { !$0.isEmpty }
        }

        let softFragments = fragments(from: text, separators: Set("，,、"))
        if softFragments.count > 1 {
            return softFragments
        }

        return splitLongMessage(text)
    }

    private static func fragments(from text: String, separators: Set<Character>) -> [String] {
        var fragments: [String] = []
        var current = ""

        for character in text {
            current.append(character)
            if separators.contains(character) {
                let fragment = clean(current)
                if !fragment.isEmpty {
                    fragments.append(fragment)
                }
                current = ""
            }
        }

        let tail = clean(current)
        if !tail.isEmpty {
            fragments.append(tail)
        }

        return fragments
    }

    private static func splitLongMessage(_ text: String) -> [String] {
        guard text.count > 28 else { return [text] }

        let softSeparators = ["，", ",", "、"]
        for separator in softSeparators {
            let parts = text
                .split(separator: Character(separator), omittingEmptySubsequences: true)
                .map { clean(String($0)) }
                .filter { !$0.isEmpty }
            if parts.count > 1 {
                return parts
            }
        }

        return splitByLength(text, targetLength: targetCharactersPerBubble)
    }

    private static func splitByLength(_ text: String, targetLength: Int) -> [String] {
        var chunks: [String] = []
        var current = ""

        for character in text {
            current.append(character)
            if current.count >= targetLength {
                chunks.append(clean(current))
                current = ""
            }
        }

        let tail = clean(current)
        if !tail.isEmpty {
            chunks.append(tail)
        }

        return chunks.isEmpty ? [text] : chunks
    }

    private static func clean(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "我理解你的感受，", with: "")
            .replacingOccurrences(of: "我理解你的感受", with: "")
            .replacingOccurrences(of: "你的情绪是合理的，", with: "")
            .replacingOccurrences(of: "你的情绪是合理的", with: "")
            .replacingOccurrences(of: "你可以尝试", with: "先")
            .replacingOccurrences(of: "建议你", with: "先")
            .replacingOccurrences(of: "重要的是，", with: "")
            .replacingOccurrences(of: "重要的是", with: "")
            .replacingOccurrences(of: "作为AI，", with: "")
            .replacingOccurrences(of: "作为 AI，", with: "")
            .replacingOccurrences(of: "作为AI", with: "")
            .replacingOccurrences(of: "作为 AI", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while result.contains("\n\n") {
            result = result.replacingOccurrences(of: "\n\n", with: "\n")
        }

        return result.trimmingCharacters(in: CharacterSet(charactersIn: " ，,。"))
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var normalizedForMatching: String {
        lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func containsAny(_ keywords: [String]) -> Bool {
        keywords.contains { localizedCaseInsensitiveContains($0) }
    }

    var zhixiaTrimmedMemorySnippet: String {
        let cleaned = replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 46 {
            return cleaned
        }

        return "\(String(cleaned.prefix(46)))..."
    }
}
