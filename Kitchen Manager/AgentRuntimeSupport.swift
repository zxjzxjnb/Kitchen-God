import Foundation

/// A model transport is deliberately smaller than the agent runtime.  The
/// runtime only knows how to send a JSON-compatible request and receive raw
/// response data, which keeps provider-specific networking out of the
/// orchestration and makes deterministic replay straightforward.
protocol AgentModelTransport {
    func send(_ payload: [String: Any], _ apiKey: String, _ baseURL: String) async throws -> Data
}

extension ModelClient: AgentModelTransport {}

struct AgentRunLimits: Equatable {
    let maxModelCalls: Int
    let maxHistoryMessages: Int
    let maxEvaluations: Int
    let maxProposals: Int
    let maxRequestBytes: Int
    let maxResponseBytes: Int
    let maxToolResultBytes: Int
    let maxTurnDuration: Duration

    nonisolated init(
        maxModelCalls: Int = 6,
        maxHistoryMessages: Int = 20,
        maxEvaluations: Int = 3,
        maxProposals: Int = 3,
        maxRequestBytes: Int = 256 * 1024,
        maxResponseBytes: Int = 128 * 1024,
        maxToolResultBytes: Int = 96 * 1024,
        maxTurnDuration: Duration = .seconds(120)
    ) {
        self.maxModelCalls = maxModelCalls
        self.maxHistoryMessages = maxHistoryMessages
        self.maxEvaluations = maxEvaluations
        self.maxProposals = maxProposals
        self.maxRequestBytes = maxRequestBytes
        self.maxResponseBytes = maxResponseBytes
        self.maxToolResultBytes = maxToolResultBytes
        self.maxTurnDuration = maxTurnDuration
    }

    static let `default` = AgentRunLimits()

    func validate() throws {
        guard maxModelCalls > 0, maxHistoryMessages > 0,
              maxEvaluations > 0, maxProposals > 0,
              maxRequestBytes > 0, maxResponseBytes > 0, maxToolResultBytes > 0,
              maxTurnDuration > .zero else {
            throw AgentError.invalid("Agent 运行上限必须是正数")
        }
    }
}

enum AgentToolName: String, CaseIterable, Codable, Hashable {
    case getKitchenContext = "get_kitchen_context"
    case getHouseholdPreferences = "get_household_preferences"
    case searchRecipes = "search_recipes"
    case getRecipe = "get_recipe"
    case evaluateMealProposal = "evaluate_meal_proposal"
    case prepareKitchenChange = "prepare_kitchen_change"

    var description: String {
        switch self {
        case .getKitchenContext:
            return "查询真实库存、近期菜单、购物和预算。payload 为 {inventoryQuery:可选食材名,inventoryOffset:库存分页偏移,shoppingOffset:购物分页偏移,date:可选yyyy-MM-dd}，每页最多60条；按需翻页。"
        case .getHouseholdPreferences:
            return "查询家庭偏好。payload 为 {}"
        case .searchRecipes:
            return "在应用内置菜谱库（\(RecipeLibrary.recipes.count) 道家常菜）中查找做法。payload 为 {query:可选菜名或关键词,ingredients:可选想用上的食材数组,tags:可选标签数组（" + RecipeLibrary.allTags.joined(separator: "、") + "）,maxMinutes:可选整数,servings:可选整数,limit:可选，最多12}，所有字段都可省略。结果已排除与家庭忌口冲突的菜，按想用的食材、库存覆盖和临期食材排序；missing 是库存不足的主料，usesExpiring 是会用上的临期食材。"
        case .getRecipe:
            return "读取一道内置菜谱的完整用料、常备调料和步骤。payload 为 {recipeID:search_recipes 返回的 ID,servings:可选整数}。"
        case .evaluateMealProposal:
            return "校验并展示餐单，返回 proposalID 和 evaluation。payload 为 MealProposal JSON；id 和 dishes[].id 可省略；servings、minutes 为整数或 null（也接受数字字符串）。使用内置菜谱的菜品只写 {recipeID}，应用会按 servings 填入菜名、用料和步骤；不带 recipeID 的菜品是模型草案，必须列出 name、ingredients[{name,quantity,unit}] 和 steps。不要填写 source。每轮最多三个方案，修改已有方案时保留 ID。"
        case .prepareKitchenChange:
            return "生成用户确认卡。payload 为 {kind:schedule|shopping|complete|profile|checkout|deleteMeals,proposalID:已校验餐单的UUID,date:yyyy-MM-dd,slot:breakfast|lunch|dinner|drinks,addShopping:布尔,profile:偏好补丁}，仅提交操作需要的字段。profile 支持 servings,minutes,exclusions,preferences,equipment；省略保留原值，数组字段提供完整新列表，空数组清空，人数和分钟可用 null 清除。checkout 还需 purchases 数组，每项包含 UUID id、shoppingItemID、name、quantity（字符串）、unit、unitPrice、category；deleteMeals 还需 mealTargets:[{date,slot}]。所有变更均由用户在应用确认。"
        }
    }
}

enum ToolRegistry {
    static let descriptions: [String: String] = descriptions(for: Set(AgentToolName.allCases))

    static var schemas: [[String: Any]] {
        schemas(for: Set(AgentToolName.allCases))
    }

    static func descriptions(for allowedTools: Set<AgentToolName>) -> [String: String] {
        Dictionary(uniqueKeysWithValues: allowedTools.map { ($0.rawValue, $0.description) })
    }

    static func schemas(for allowedTools: Set<AgentToolName>) -> [[String: Any]] {
        allowedTools.sorted { $0.rawValue < $1.rawValue }.map { tool in
            [
                "type": "function",
                "function": [
                    "name": tool.rawValue,
                    "description": tool.description,
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "payload": [
                                "type": "string",
                                "description": "JSON 编码的工具参数"
                            ]
                        ],
                        "required": ["payload"],
                        "additionalProperties": false
                    ]
                ]
            ]
        }
    }
}

struct ParsedAgentToolCall {
    let id: String
    let name: String
    let payload: String
}

struct ParsedAgentReply {
    let text: String
    let toolCalls: [ParsedAgentToolCall]
    let presentation: AgentReply?
    /// The original assistant message is retained for native tool transports;
    /// providers require that message to precede the tool results.
    let assistantMessage: [String: Any]

    init(
        text: String,
        toolCalls: [ParsedAgentToolCall],
        presentation: AgentReply? = nil,
        assistantMessage: [String: Any]
    ) {
        self.text = text
        self.toolCalls = toolCalls
        self.presentation = presentation
        self.assistantMessage = assistantMessage
    }
}

enum AgentResponseParser {
    static func parse(_ data: Data, transport: AgentTransport) throws -> ParsedAgentReply {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentError.invalid("模型响应格式无效")
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            if let error = root["error"] as? [String: Any],
               let message = error["message"] as? String,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw AgentError.invalid("模型返回错误：" + message)
            }
            throw AgentError.invalid("模型响应格式无效")
        }

        let content = assistantText(in: message["content"])
        switch transport {
        case .nativeTools:
            let calls = try parseNativeCalls(message["tool_calls"])
            let envelope = contentObject(from: content)
            if let inlineTool = envelope?["tool"], !(inlineTool is NSNull) {
                throw AgentError.invalid("原生工具模式要求在 tool_calls 中调用工具")
            }
            let presentation = envelope.flatMap { AgentReply.from(object: $0) }
            return ParsedAgentReply(
                text: presentation?.compactText ?? content,
                toolCalls: calls,
                presentation: presentation,
                assistantMessage: message
            )
        case .structuredJSON:
            guard try parseNativeCalls(message["tool_calls"]).isEmpty else {
                throw AgentError.invalid("结构化 JSON 模式要求在 content 中调用工具")
            }
            let envelopeText = stripCodeFenceIfNeeded(content)
            guard let envelopeData = envelopeText.data(using: .utf8),
                  let envelope = try JSONSerialization.jsonObject(with: envelopeData) as? [String: Any] else {
                throw AgentError.invalid("需要结构化 JSON 回复")
            }
            let presentation = AgentReply.from(object: envelope)
            let text = (envelope["text"] as? String ?? presentation?.compactText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawTool = envelope["tool"] else {
                return ParsedAgentReply(text: text, toolCalls: [], presentation: presentation, assistantMessage: message)
            }
            if rawTool is NSNull { return ParsedAgentReply(text: text, toolCalls: [], presentation: presentation, assistantMessage: message) }
            guard let tool = rawTool as? String, !tool.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentError.invalid("结构化回复中的工具名称无效")
            }
            let payload = try payloadString(from: envelope["payload"] ?? "{}")
            return ParsedAgentReply(
                text: text,
                toolCalls: [ParsedAgentToolCall(id: UUID().uuidString, name: tool, payload: payload)],
                presentation: presentation,
                assistantMessage: message
            )
        }
    }

    /// Shared by the legacy recipe assistant and the conversational agent.
    static func assistantContent(from data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentError.invalid("模型响应格式无效")
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            if let error = root["error"] as? [String: Any],
               let message = error["message"] as? String,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw AgentError.invalid("模型返回错误：" + message)
            }
            throw AgentError.invalid("模型响应格式无效")
        }
        let content = assistantText(in: message["content"])
        guard !content.isEmpty else { throw AgentError.invalid("模型返回了空内容") }
        return stripCodeFenceIfNeeded(content)
    }

    private static func parseNativeCalls(_ value: Any?) throws -> [ParsedAgentToolCall] {
        guard let value, !(value is NSNull) else { return [] }
        guard let rawCalls = value as? [[String: Any]] else { throw AgentError.invalid("tool_calls 必须是数组") }
        return try rawCalls.map { call in
            guard let id = call["id"] as? String, !id.isEmpty,
                  let function = call["function"] as? [String: Any],
                  let name = function["name"] as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentError.invalid("工具调用格式无效")
            }
            let arguments = function["arguments"] ?? [:]
            let argumentData: Data
            if let string = arguments as? String {
                let normalized = stripCodeFenceIfNeeded(string)
                guard let data = normalized.data(using: .utf8) else { throw AgentError.invalid("工具参数无效") }
                argumentData = data
            } else {
                guard JSONSerialization.isValidJSONObject(arguments),
                      let data = try? JSONSerialization.data(withJSONObject: arguments) else {
                    throw AgentError.invalid("工具参数无效")
                }
                argumentData = data
            }
            guard let object = try JSONSerialization.jsonObject(with: argumentData) as? [String: Any] else {
                throw AgentError.invalid("工具参数必须是 JSON 对象")
            }
            let payload = try payloadString(from: object["payload"] ?? object)
            return ParsedAgentToolCall(id: id, name: name, payload: payload)
        }
    }

    private static func payloadString(from value: Any) throws -> String {
        if value is NSNull { return "{}" }
        if let string = value as? String {
            let trimmed = stripCodeFenceIfNeeded(string)
            guard !trimmed.isEmpty else { return "{}" }
            guard let data = trimmed.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) != nil else {
                throw AgentError.invalid("工具 payload 必须是 JSON")
            }
            return trimmed
        }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else {
            throw AgentError.invalid("工具 payload 必须是 JSON")
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func assistantText(in value: Any?) -> String {
        if let text = value as? String { return text }
        if let parts = value as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        return ""
    }

    private static func contentObject(from content: String) -> [String: Any]? {
        let data = Data(stripCodeFenceIfNeeded(content).utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func stripCodeFenceIfNeeded(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        guard !lines.isEmpty else { return trimmed }
        lines.removeFirst()
        if lines.last?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") == true {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
