import SwiftUI

struct ChatDish: Identifiable, Codable {
    var id = UUID()
    let name: String
    let ingredients: [String]
    let steps: String
    let destination: KitchenRoute

    var actionTitle: String {
        destination == .shopping ? "查看购物清单" : "查看菜单"
    }
}

struct ChatMessage: Identifiable, Codable {
    enum Role: String, Codable { case user, assistant }

    var id = UUID()
    let role: Role
    let text: String
    var dish: ChatDish?
    var reply: AgentReply? = nil
}

/// Conversation presentation state; the runtime owns model and tool orchestration.
@MainActor
@Observable
final class ChatSession {
    enum Phase: Equatable {
        case idle
        case waiting
        case failed
    }

    typealias Responder = @MainActor (String) async throws -> ChatMessage

    static let starters = ["今晚吃什么", "哪些食材先吃"]

    var runtime: DietAgentRuntime?
    var errorMessage: String?
    private var operationID = UUID()
    private var archiveURL: URL?
    struct ConversationSummary: Identifiable {
        var id: UUID
        var title: String
        var updatedAt: Date
        var messageCount: Int
    }
    private struct Archive: Codable {
        var messages: [ChatMessage]; var proposals: [MealProposal]; var pending: KitchenChange?
        var operationID: UUID?; var pendingPrompt: String?
        var id: UUID?; var title: String?; var updatedAt: Date?; var draft: String?
        var hasContent: Bool { !messages.isEmpty || !(draft ?? "").isEmpty || !proposals.isEmpty || pending != nil }
    }
    private struct Library: Codable {
        var version = 1
        var activeID: UUID
        var conversations: [Archive]
    }
    private(set) var activeConversationID = UUID()
    private var conversations: [Archive] = []
    var conversationHistory: [ConversationSummary] {
        conversations.compactMap { entry in
            guard let id = entry.id else { return nil }
            return ConversationSummary(id: id, title: entry.title ?? "新对话", updatedAt: entry.updatedAt ?? .distantPast, messageCount: entry.messages.count)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
    func connect(store: KitchenStore, archiveURL: URL? = nil) {
        guard runtime == nil else { return }
        runtime = DietAgentRuntime(store: store)
        self.archiveURL = archiveURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("kitchen_chat.json")
        guard let url = self.archiveURL, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            if let library = try? JSONDecoder().decode(Library.self, from: data) {
                guard library.version == 1 else { throw AgentError.invalid("对话存档版本暂不支持") }
                conversations = library.conversations.filter { $0.hasContent && $0.id != nil }
                activeConversationID = library.activeID
                if let active = conversations.first(where: { $0.id == library.activeID }) {
                    restore(active)
                } else if let fallback = conversations.max(by: { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }) {
                    // Repair an archive whose active ID was deleted or lost
                    // during an interrupted write instead of presenting an
                    // empty, detached conversation.
                    activeConversationID = fallback.id ?? UUID()
                    restore(fallback)
                    _ = writeLibrary()
                }
            } else {
                var legacy = try JSONDecoder().decode(Archive.self, from: data)
                let backup = url.deletingPathExtension().appendingPathExtension("single-conversation.json")
                if !FileManager.default.fileExists(atPath: backup.path) { try data.write(to: backup, options: [.atomic]) }
                legacy.id = activeConversationID
                legacy.title = String((legacy.messages.first(where: { $0.role == .user })?.text ?? "之前的对话").prefix(30))
                legacy.updatedAt = Date()
                conversations = legacy.hasContent ? [legacy] : []; restore(legacy)
                // Persist the converted library immediately. The backup above
                // remains the untouched source if the atomic rewrite fails.
                _ = writeLibrary()
            }
        } catch {
            self.archiveURL = nil // Preserve an unreadable archive; never silently overwrite it.
            errorMessage = "无法读取对话存档，原文件已保留。本次对话暂不保存：" + error.localizedDescription
        }
    }
    private func restore(_ archive: Archive) {
        operationID = archive.operationID ?? UUID()
        messages = archive.messages; draft = archive.draft ?? ""
        pendingPrompt = archive.pendingPrompt
        phase = pendingPrompt == nil ? .idle : .failed
        if pendingPrompt != nil { errorMessage = "上次回复中断，可以重试。" }
        if let runtime {
            runtime.proposals = archive.proposals.map(RecipeLibrary.verified)
            runtime.pending = archive.pending
            if runtime.pending != nil { runtime.stage = .awaitingConfirmation }
            for proposal in runtime.proposals {
                runtime.evaluations[proposal.id] = try? MealBalanceService.evaluate(proposal, store: runtime.store)
            }
        }
    }
    @discardableResult private func writeLibrary() -> Bool {
        guard let archiveURL else { return true }
        do {
            try JSONEncoder().encode(Library(activeID: activeConversationID, conversations: conversations)).write(to: archiveURL, options: [.atomic])
            return true
        } catch { errorMessage = "对话保存失败：" + error.localizedDescription; return false }
    }
    @discardableResult private func persist() -> Bool {
        let old = conversations.first(where: { $0.id == activeConversationID })
        if !messages.isEmpty || !draft.isEmpty {
            let archive = Archive(messages: messages, proposals: runtime?.proposals ?? [], pending: runtime?.pending,
                                  operationID: operationID, pendingPrompt: pendingPrompt, id: activeConversationID,
                                  title: old?.title ?? String((messages.first(where: { $0.role == .user })?.text ?? "新对话").prefix(30)),
                                  updatedAt: Date(), draft: draft)
            conversations.removeAll { $0.id == activeConversationID }; conversations.append(archive)
        }
        return writeLibrary()
    }
    func saveConversation() { persist() }
    private func stopForNavigation() {
        requestID = nil; replyTask?.cancel(); replyTask = nil
        pendingPrompt = nil; phase = .idle; errorMessage = nil
        expandedDishIDs = []
        if let old = runtime {
            runtime = DietAgentRuntime(store: old.store, client: old.client, limits: old.limits, harness: old.harness)
        }
    }
    func openConversation(_ id: UUID) {
        guard id != activeConversationID, persist(), let archive = conversations.first(where: { $0.id == id }) else { return }
        stopForNavigation(); activeConversationID = id; restore(archive); writeLibrary()
    }
    func renameConversation(_ id: UUID, title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let old = conversations[index]; conversations[index].title = String(title.prefix(80))
        if !writeLibrary() { conversations[index] = old }
    }
    func deleteConversation(_ id: UUID) {
        let old = conversations; let oldActive = activeConversationID
        conversations.removeAll { $0.id == id }
        if id == activeConversationID { activeConversationID = UUID() }
        guard writeLibrary() else { conversations = old; activeConversationID = oldActive; return }
        if id == oldActive { stopForNavigation(); messages = []; draft = "" }
    }
    func cancel() {
        requestID = nil; replyTask?.cancel(); replyTask = nil; phase = .idle
        pendingPrompt = nil
        runtime?.stage = .cancelled; persist()
    }
    func confirmPending(_ changeID: UUID) {
        guard let runtime, runtime.pending?.id == changeID, phase != .waiting else { return }
        do {
            guard let receipt = try runtime.confirmPending() else { return }
            messages.append(ChatMessage(role: .assistant, text: "已完成：" + receipt.summary))
            persist()
        } catch { errorMessage = error.localizedDescription; persist() }
    }

    func dismissPending(_ changeID: UUID) {
        guard runtime?.pending?.id == changeID, phase != .waiting else { return }
        runtime?.dismissPending()
        persist()
    }

    /// Prepares the confirmation card for a proposal the user scheduled from its card.
    func schedule(_ proposalID: UUID, date: String, slot: MealSlot, addShopping: Bool) {
        guard let runtime, phase != .waiting else { return }
        errorMessage = nil
        do { try runtime.prepareSchedule(proposalID: proposalID, date: date, slot: slot, addShopping: addShopping) }
        catch { errorMessage = error.localizedDescription }
        persist()
    }

    func undo(_ id: UUID) {
        guard let runtime, phase != .waiting else { return }
        do { messages.append(ChatMessage(role: .assistant, text: try runtime.executor.undo(id))); persist() }
        catch { errorMessage = error.localizedDescription }
    }
    var draft = ""
    private(set) var messages: [ChatMessage] = []
    private(set) var phase: Phase = .idle
    private(set) var expandedDishIDs: Set<UUID> = []

    @ObservationIgnored private let responder: Responder
    @ObservationIgnored private var replyTask: Task<Void, Never>?
    @ObservationIgnored private var requestID: UUID?
    @ObservationIgnored private var pendingPrompt: String?

    init(responder: @escaping Responder = ChatSession.demoReply) {
        self.responder = responder
    }

    var canSend: Bool {
        phase != .waiting && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send() {
        guard canSend else { return }
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil
        messages.append(ChatMessage(role: .user, text: prompt))
        draft = ""
        if let change = runtime?.pending {
            if ["确认", "确认变更", "确定", "执行"].contains(prompt) {
                pendingPrompt = nil
                phase = .idle
                confirmPending(change.id)
                return
            }
            if ["取消", "取消变更", "不要了", "先不"].contains(prompt) || DietAgentRuntime.isUndoCommand(prompt) {
                pendingPrompt = nil
                phase = .idle
                dismissPending(change.id)
                return
            }
            runtime?.dismissPending()
        }
        operationID = UUID()
        requestReply(to: prompt)
    }

    /// Sends a ready-made question (a starter or a kitchen-page shortcut).
    /// While a reply is pending or the user has an unsent draft, nothing is sent:
    /// the question waits in the composer only if the composer is empty.
    func ask(_ prompt: String) {
        guard draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = prompt
        if phase != .waiting { send() }
    }

    func retry() {
        guard phase == .failed, let pendingPrompt else { return }
        errorMessage = nil
        requestReply(to: pendingPrompt)
    }

    func newConversation() {
        guard persist() else { return }
        stopForNavigation()
        activeConversationID = UUID(); operationID = UUID()
        messages = []; draft = ""; writeLibrary()
    }

    func toggleDish(_ id: UUID) {
        if !expandedDishIDs.insert(id).inserted {
            expandedDishIDs.remove(id)
        }
    }

    private func requestReply(to prompt: String) {
        replyTask?.cancel()
        let id = UUID()
        requestID = id
        pendingPrompt = prompt
        phase = .waiting
        let respond = responder
        let runtime = runtime
        let history = messages
        let operationID = operationID
        persist()
        replyTask = Task { [weak self] in
            do {
                let reply: ChatMessage
                if let runtime { reply = try await runtime.run(prompt: prompt, history: history, operationID: operationID) }
                else { reply = try await respond(prompt) }
                // Also rejects responders that finish despite cancellation.
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                self.messages.append(reply)
                self.phase = .idle
                self.pendingPrompt = nil
                self.persist()
                self.replyTask = nil
                self.requestID = nil
            } catch {
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
                self.phase = .failed
                self.persist()
                self.replyTask = nil
            }
        }
    }

    static func demoReply(to prompt: String) async throws -> ChatMessage {
        try await Task.sleep(for: .milliseconds(650))
        return exampleReply(to: prompt)
    }

    private static func exampleReply(to prompt: String) -> ChatMessage {
        switch prompt {
        case starters[0]:
            return ChatMessage(
                role: .assistant,
                text: "来一道简单的家常菜，配碗米饭就很好。",
                dish: ChatDish(
                    name: "番茄炒蛋",
                    ingredients: ["番茄 2 个", "鸡蛋 3 个"],
                    steps: "鸡蛋炒至刚凝固，盛出。番茄炒出汁，再倒入鸡蛋翻匀，按口味调味。",
                    destination: .mealPlan
                )
            )
        case starters[1]:
            return ChatMessage(
                role: .assistant,
                text: "拿菠菜举个例子：先确认仍然新鲜，再做一碗热汤。这里用的是示例食材。",
                dish: ChatDish(
                    name: "菠菜豆腐汤",
                    ingredients: ["菠菜 1 把", "豆腐 1 块"],
                    steps: "菠菜洗净、焯水。豆腐切块放入沸水，煮热后加入菠菜，简单调味。",
                    destination: .shopping
                )
            )
        default:
            return ChatMessage(role: .assistant, text: "我还没接上模型，现在只能演示。试试「今晚吃什么」或「哪些食材先吃」，看看菜品卡片长什么样。")
        }
    }

    #if DEBUG
    enum PreviewScenario: String { case conversation, waiting, failure, longReply }

    /// Live-runtime fixture: evaluated proposals from the recipe library on this kitchen's
    /// stock, for reviewing the proposal and confirmation cards without a model.
    /// The conversation is archived to a temporary file, not the user's.
    func loadProposalPreview(store: KitchenStore, withPendingChange: Bool) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kitchen_chat_preview.json")
        try? FileManager.default.removeItem(at: url)
        connect(store: store, archiveURL: url)
        guard let runtime else { return }
        let servings = store.agentState.profile.servings ?? 2
        let recipes = ["番茄炒蛋", "蒜蓉西兰花"].compactMap(RecipeLibrary.match(dishName:))
        runtime.proposals = recipes.map { recipe in
            let dish = RecipeLibrary.dish(for: recipe, servings: servings)
            return MealProposal(id: UUID(), servings: servings, minutes: recipe.minutes, dishes: [dish],
                                source: RecipeLibrary.proposalSource(for: [dish]))
        }
        for proposal in runtime.proposals {
            runtime.evaluations[proposal.id] = try? MealBalanceService.evaluate(proposal, store: store)
        }
        messages = [
            ChatMessage(role: .user, text: "今晚吃什么"),
            ChatMessage(role: .assistant, text: "按灶上现有的东西，挑了两道，你看哪道合适。"),
        ]
        if withPendingChange, let target = KitchenBrief.upcomingTargets().first,
           let proposal = runtime.proposals.first(where: { runtime.evaluations[$0.id]?.status == .checked }) {
            // Scheduled after the transcript is on screen, the way a tap on the card would.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                schedule(proposal.id, date: target.dateKey, slot: target.slot,
                         addShopping: runtime.evaluations[proposal.id]?.missing.isEmpty == false)
            }
        }
    }

    static func preview(_ scenario: PreviewScenario) -> ChatSession {
        let session = ChatSession()
        session.messages = [ChatMessage(role: .user, text: starters[0])]
        switch scenario {
        case .conversation:
            session.messages.append(exampleReply(to: starters[0]))
        case .waiting:
            session.phase = .waiting
        case .failure:
            session.phase = .failed
            session.pendingPrompt = starters[0]
        case .longReply:
            session.messages.append(ChatMessage(
                role: .assistant,
                text: Array(repeating: "把做饭的节奏放慢一点。先洗好番茄，切成小块；鸡蛋打散后再开火。鸡蛋刚凝固就盛出，番茄多炒一会儿，等汁水出来，再把鸡蛋倒回锅里。", count: 5).joined(separator: "\n\n")
            ))
        }
        return session
    }
    #endif
}
