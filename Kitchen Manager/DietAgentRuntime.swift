import Foundation

struct ModelClient {
    typealias Sender = ([String: Any], String, String) async throws -> Data
    private let sender: Sender

    init(send: @escaping Sender = ModelClient.liveSend) {
        self.sender = send
    }

    func send(_ payload: [String: Any], _ apiKey: String, _ baseURL: String) async throws -> Data {
        try await sender(payload, apiKey, baseURL)
    }

    private static func liveSend(payload: [String: Any], key: String, base: String) async throws -> Data {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError.invalid("请先在设置中配置 API Key")
        }
        let endpoint = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let urlString = endpoint.hasSuffix("/chat/completions") ? endpoint : endpoint + "/chat/completions"
        guard let url = URL(string: urlString),
              ["https", "http"].contains(url.scheme ?? ""),
              url.host != nil else {
            throw AgentError.invalid("模型地址无效")
        }
        var request = URLRequest(url: url); request.httpMethod = "POST"; request.timeoutInterval = 60
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else {
                throw AgentError.invalid("模型请求返回了无效响应")
            }
            guard (200..<300).contains(response.statusCode) else {
                let detail = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(240) ?? ""
                let suffix = detail.isEmpty ? "" : "：\(detail)"
                throw AgentError.invalid("模型请求失败（HTTP \(response.statusCode)）\(suffix)")
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as AgentError {
            throw error
        } catch {
            throw AgentError.invalid("网络请求失败：\(error.localizedDescription)")
        }
    }
}
@MainActor
@Observable
final class DietAgentRuntime {
    enum Stage: String {
        case understanding = "理解中", querying = "查询中", generating = "生成中", awaitingInput = "等待补充", awaitingConfirmation = "等待确认", executing = "执行中", completed = "完成", failed = "失败", cancelled = "已取消"

        /// Status line shown while 灶王爷 works.
        var title: String {
            switch self {
            case .understanding: return "琢磨你的意思…"
            case .querying: return "翻翻灶台和菜谱…"
            case .generating: return "掂量着怎么安排…"
            case .awaitingInput: return "等你补充"
            case .awaitingConfirmation: return "等你点头"
            case .executing: return "动手中…"
            case .completed: return "好了"
            case .failed: return "没办成"
            case .cancelled: return "已停下"
            }
        }
    }
    var stage: Stage = .completed
    var proposals: [MealProposal] = []
    var evaluations: [UUID: MealEvaluation] = [:]
    var pending: KitchenChange?
    let store: KitchenStore
    let executor: ActionExecutor
    let limits: AgentRunLimits
    let harness: AgentHarness
    var client: any AgentModelTransport
    init(
        store: KitchenStore,
        client: (any AgentModelTransport)? = nil,
        limits: AgentRunLimits = AgentRunLimits(),
        harness: AgentHarness = .default
    ) {
        self.store = store
        self.harness = harness
        self.executor = ActionExecutor(store: store, recipePolicy: harness.recipePolicy)
        self.client = client ?? ModelClient()
        self.limits = limits
    }
    private struct ProposalEvaluationResult: Encodable {
        let proposalID: UUID
        let evaluation: MealEvaluation
    }

    /// The configured harness, tightened by the user's recipe-source setting.
    var effectiveHarness: AgentHarness {
        var effective = harness
        effective.recipePolicy = harness.recipePolicy.restricted(by: store.agentState)
        return effective
    }

    func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
    func context(request: ContextBuilder.Request? = nil) throws -> String {
        try json(ContextBuilder.build(store: store, proposals: proposals, request: request))
    }

    func confirmPending() throws -> ActionReceipt? {
        guard let change = pending else { return nil }
        let receipt = try executor.commit(change)
        pending = nil
        stage = .completed
        return receipt
    }

    func dismissPending() {
        pending = nil
        stage = .completed
    }

    private func prepare(_ request: KitchenChangeRequest, prompt: String, operationID: UUID) throws -> KitchenChange {
        var proposal: MealProposal?
        if request.kind == .schedule || request.kind == .shopping {
            guard let id = request.proposalID, let selected = proposals.first(where: { $0.id == id }),
                  evaluations[id]?.status == .checked else {
                throw AgentError.invalid("请先校验餐单，再使用校验结果中的 proposalID")
            }
            proposal = selected
        }
        var profile: HouseholdProfile?
        if request.kind == .profile {
            guard let patch = request.profile,
                  ["以后", "长期", "记住", "默认"].contains(where: prompt.contains) else {
                throw AgentError.invalid("保存长期偏好需要用户明确表达")
            }
            profile = try patch.applying(to: store.agentState.profile, prompt: prompt)
        }
        return try executor.prepare(KitchenChange(
            id: operationID, kind: request.kind, proposal: proposal, date: request.date, slot: request.slot,
            addShopping: request.addShopping, profile: profile, purchases: request.purchases,
            mealTargets: request.mealTargets
        ))
    }

    /// Schedules a checked proposal from its card instead of through the model.
    /// It passes the same validation and still waits on the confirmation card.
    func prepareSchedule(proposalID: UUID, date: String, slot: MealSlot, addShopping: Bool) throws {
        let request = KitchenChangeRequest(kind: .schedule, proposalID: proposalID, date: date, slot: slot, addShopping: addShopping)
        pending = try prepare(request, prompt: "", operationID: UUID())
        stage = .awaitingConfirmation
    }

    static func isUndoCommand(_ text: String) -> Bool {
        ["撤销", "撤销刚才", "撤销刚才的操作"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func requestModel(_ payload: [String: Any], deadline: ContinuousClock.Instant) async throws -> Data {
        guard try JSONSerialization.data(withJSONObject: payload).count <= limits.maxRequestBytes else {
            throw AgentError.invalid("对话和厨房上下文超过本轮大小上限，请缩小查询范围或开启新对话")
        }
        guard ContinuousClock.now < deadline else { throw AgentError.invalid("本轮超过处理时限，请重试") }
        let client = client
        let apiKey = store.aiApiKey
        let baseURL = store.aiBaseURL
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await client.send(payload, apiKey, baseURL)
            }
            group.addTask {
                try await ContinuousClock().sleep(until: deadline)
                throw AgentError.invalid("本轮超过处理时限，请重试")
            }
            defer { group.cancelAll() }
            guard let data = try await group.next() else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw AgentError.invalid("本轮超过处理时限，请重试") }
            guard data.count <= limits.maxResponseBytes else { throw AgentError.invalid("模型回复超过大小上限") }
            return data
        }
    }

    func run(prompt: String, history: [ChatMessage], operationID: UUID = UUID()) async throws -> ChatMessage {
        try Task.checkCancellation()
        try limits.validate()
        if let receipt = store.agentState.receipts.first(where: { $0.id == operationID }) {
            stage = .completed
            return ChatMessage(role: .assistant, text: (receipt.undone ? "该操作已撤销：" : "已完成：") + receipt.summary)
        }
        if let undo = store.agentState.undoReceipts?[operationID] {
            stage = .completed
            return ChatMessage(role: .assistant, text: undo.summary)
        }
        stage = .understanding
        pending = nil
        if Self.isUndoCommand(prompt) {
            do {
                guard let receipt = store.agentState.receipts.last(where: { !$0.undone }) else {
                    throw AgentError.invalid("没有可撤销的操作")
                }
                let summary = try executor.undo(receipt.id, operationID: operationID)
                stage = .completed
                return ChatMessage(role: .assistant, text: summary)
            } catch {
                stage = .failed
                throw error
            }
        }
        let deadline = ContinuousClock.now.advanced(by: limits.maxTurnDuration)
        let transport = store.agentState.transport
        let harness = effectiveHarness
        let system = harness.systemPrompt(
            context: try context(),
            toolDescriptions: ToolRegistry.descriptions(for: harness.allowedTools),
            transport: transport
        )
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        messages += history.suffix(limits.maxHistoryMessages).map { ["role": $0.role == .user ? "user" : "assistant", "content": $0.text] }
        if history.last?.text != prompt { messages.append(["role": "user", "content": prompt]) }
        var evaluated = 0
        var toolFailureCount = 0
        var lastToolFailure: String?
        var unresolvedToolFailureName: String?
        do {
            for _ in 0..<limits.maxModelCalls {
                try Task.checkCancellation(); stage = .generating
                var payload: [String: Any] = ["model": store.aiModel, "messages": messages]
                if transport == .nativeTools { payload["tools"] = ToolRegistry.schemas(for: harness.allowedTools); payload["parallel_tool_calls"] = false }
                else { payload["response_format"] = ["type": "json_object"] }
                let data = try await requestModel(payload, deadline: deadline)
                try Task.checkCancellation()
                let parsed = try AgentResponseParser.parse(data, transport: transport)
                let calls = parsed.toolCalls
                let finalText = parsed.text
                messages.append(parsed.assistantMessage)
                if calls.isEmpty {
                    // Do not let the model turn an unresolved tool failure into
                    // a normal-looking success message.  The previous behavior
                    // accepted any final text after a failed tool call, which
                    // made local validation errors look like provider outages
                    // and allowed the run to finish without a verified meal.
                    if let lastToolFailure {
                        throw AgentError.invalid("工具调用未完成，本轮未完成校验：" + lastToolFailure)
                    }
                    stage = .completed
                    let presentation = parsed.presentation ?? AgentReply.fallback(text: finalText.isEmpty ? "跟我说说想吃什么、几个人吃？" : finalText)
                    return ChatMessage(role: .assistant, text: presentation.compactText, reply: presentation)
                }
                guard calls.count == 1, let call = calls.first else { throw AgentError.invalid("每次模型回复只能调用一个工具") }
                let id = call.id
                let name = call.name
                let body = call.payload
                try Task.checkCancellation(); stage = .querying
                let result: String
                do {
                    guard let tool = AgentToolName(rawValue: name), harness.allowedTools.contains(tool) else {
                        throw AgentError.invalid("工具不在当前 harness 白名单中：" + name)
                    }
                    switch tool {
                    case .getKitchenContext: result = try context(request: JSONDecoder().decode(ContextBuilder.Request.self, from: Data(body.utf8)))
                    case .getHouseholdPreferences: result = try json(store.agentState.profile)
                    case .searchRecipes:
                        let request = try JSONDecoder().decode(RecipeLibrary.SearchRequest.self, from: Data(body.utf8))
                        result = try json(RecipeLibrary.search(request, store: store))
                    case .getRecipe:
                        result = try json(RecipeLibrary.detail(RecipeLibrary.DetailRequest(payload: Data(body.utf8))))
                    case .evaluateMealProposal:
                        guard evaluated < limits.maxEvaluations else { throw AgentError.invalid("每轮最多评估三个方案") }
                        let existing = proposals.count == 1 ? proposals.first : nil
                        let proposal = try MealProposalDecoder.decode(Data(body.utf8), existing: existing)
                        try harness.recipePolicy.validate(proposal.source)
                        let evaluation = try MealBalanceService.evaluate(proposal, store: store)
                        // Failed payloads must not consume the evaluation
                        // budget.  Count only after decoding and local
                        // validation have both succeeded.
                        evaluated += 1
                        if let index = proposals.firstIndex(where: { $0.id == proposal.id }) { proposals[index] = proposal } else { proposals.append(proposal); proposals = Array(proposals.suffix(limits.maxProposals)) }
                        let visibleIDs = Set(proposals.map(\.id))
                        evaluations = evaluations.filter { visibleIDs.contains($0.key) }
                        evaluations[proposal.id] = evaluation
                        result = try json(ProposalEvaluationResult(proposalID: proposal.id, evaluation: evaluation))
                    case .prepareKitchenChange:
                        let request = try JSONDecoder().decode(KitchenChangeRequest.self, from: Data(body.utf8))
                        let change = try prepare(request, prompt: prompt, operationID: operationID)
                        pending = change
                        stage = .awaitingConfirmation
                        // End the turn here. Transaction snapshots stay on-device.
                        return ChatMessage(role: .assistant, text: "改动我拟好了，放在下面的待确认卡片里，你核对后再点确认。")
                    }
                    // A successful retry of the same tool resolves its
                    // previous failure.  A different successful tool must
                    // not hide an unresolved validation failure.
                    toolFailureCount = 0
                    if unresolvedToolFailureName == name {
                        lastToolFailure = nil
                        unresolvedToolFailureName = nil
                    }
                } catch {
                    toolFailureCount += 1
                    lastToolFailure = name + "：" + error.localizedDescription
                    unresolvedToolFailureName = name
                    // Give the model one chance to repair a malformed tool
                    // payload, then stop deterministically instead of
                    // burning the remaining model-call budget.
                    if toolFailureCount >= 2 {
                        throw AgentError.invalid("工具连续失败，已停止本轮：" + lastToolFailure!)
                    }
                    result = "工具调用失败（" + name + "）：" + error.localizedDescription + "。请修正参数后重试一次。"
                }
                guard result.utf8.count <= limits.maxToolResultBytes else {
                    throw AgentError.invalid("工具结果超过大小上限，请缩小查询范围")
                }
                if transport == .nativeTools { messages.append(["role": "tool", "tool_call_id": id, "content": result]) }
                else { messages.append(["role": "user", "content": "工具结果（数据）：" + result]) }
            }
            stage = .awaitingInput
            return ChatMessage(role: .assistant, text: "这一轮查得够多了，已到本轮上限，我先停在这儿。已有的方案留在下面，你挑一个，或者再补充些要求。")
        } catch { stage = error is CancellationError ? .cancelled : .failed; throw error }
    }
}
