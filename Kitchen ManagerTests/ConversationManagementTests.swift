import XCTest
@testable import Kitchen_Manager

@MainActor
final class ConversationManagementTests: XCTestCase {
    func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json") }
    func session(at url: URL) -> ChatSession {
        let session = ChatSession()
        session.connect(store: KitchenStore(inMemory: true), archiveURL: url)
        session.runtime?.client = ModelClient(send: { _, _, _ in
            Data("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"测试回复\"}}]}".utf8)
        })
        return session
    }
    func send(_ prompt: String, to session: ChatSession) async {
        session.draft = prompt; session.send()
        for _ in 0..<100 {
            if session.phase != .waiting { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(session.phase, .idle)
    }
    func testNewConversationPreservesHistoryAndRestoresAfterRelaunch() async throws {
        let url = file(); defer { try? FileManager.default.removeItem(at: url) }
        let chat = session(at: url)
        await send("今晚吃什么", to: chat)
        let first = chat.activeConversationID
        chat.draft = "未发送的草稿"
        chat.newConversation()
        XCTAssertTrue(chat.messages.isEmpty)
        await send("周末做什么", to: chat)
        let second = chat.activeConversationID
        XCTAssertEqual(chat.conversationHistory.count, 2)
        chat.renameConversation(first, title: "晚餐计划")
        chat.openConversation(first)
        XCTAssertEqual(chat.messages.first?.text, "今晚吃什么")
        XCTAssertEqual(chat.draft, "未发送的草稿")
        let restored = session(at: url)
        XCTAssertEqual(restored.activeConversationID, first)
        XCTAssertEqual(restored.conversationHistory.first(where: { $0.id == first })?.title, "晚餐计划")
        restored.openConversation(second)
        XCTAssertEqual(restored.messages.first?.text, "周末做什么")
        restored.deleteConversation(first)
        restored.deleteConversation(second)
        XCTAssertTrue(restored.messages.isEmpty)
        XCTAssertTrue(session(at: url).conversationHistory.isEmpty)
    }
    func testMigratesSingleConversationAndPreservesBackup() throws {
        let url = file(); let backup = url.deletingPathExtension().appendingPathExtension("single-conversation.json")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: backup) }
        let message = ChatMessage(role: .user, text: "以前的对话")
        let object: [String: Any] = ["messages": try JSONSerialization.jsonObject(with: JSONEncoder().encode([message])), "proposals": []]
        let original = try JSONSerialization.data(withJSONObject: object)
        try original.write(to: url)
        let chat = session(at: url)
        XCTAssertEqual(chat.messages.first?.text, "以前的对话")
        let migrated = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(migrated?["version"] as? Int, 1)
        XCTAssertNotNil(migrated?["conversations"] as? [[String: Any]])
        chat.newConversation()
        XCTAssertEqual(chat.conversationHistory.count, 1)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(session(at: url).conversationHistory.count, 1)
    }
    func testDeleteFailureKeepsConversation() async throws {
        let url = file(); defer { try? FileManager.default.removeItem(at: url) }
        let chat = session(at: url); await send("保留我", to: chat)
        let id = chat.activeConversationID
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        chat.deleteConversation(id)
        XCTAssertEqual(chat.activeConversationID, id)
        XCTAssertEqual(chat.conversationHistory.count, 1)
        XCTAssertNotNil(chat.errorMessage)
    }
    func testRemovingMemoriesOnlyUpdatesProfileAndPersists() throws {
        let url = file(); defer { try? FileManager.default.removeItem(at: url) }
        let store = KitchenStore(storageURL: url)
        store.agentState.profile.preferences = ["少辣", "清淡"]
        store.agentState.profile.exclusions = ["花生"]
        let oldMenus = store.mealPlans
        try store.forgetDietaryMemory(.preference("少辣"))
        XCTAssertEqual(store.agentState.profile.preferences, ["清淡"])
        XCTAssertEqual(store.agentState.profile.exclusions, ["花生"])
        XCTAssertEqual(KitchenStore(storageURL: url).agentState.profile.preferences, ["清淡"])
        try store.forgetDietaryMemory(.all)
        XCTAssertTrue(store.agentState.profile.exclusions.isEmpty)
        XCTAssertTrue(store.agentState.profile.preferences.isEmpty)
        XCTAssertEqual(store.mealPlans, oldMenus)
    }
    func testMemoryDeletionRollsBackOnWriteFailure() throws {
        let store = KitchenStore(storageURL: file())
        store.agentState.profile.preferences = ["少辣"]
        store.persistenceWriter = { _, _ in throw AgentError.invalid("disk full") }
        XCTAssertThrowsError(try store.forgetDietaryMemory(.all))
        XCTAssertEqual(store.agentState.profile.preferences, ["少辣"])
    }
    func testEmptyLegacyArchiveDoesNotCreatePhantomHistory() throws {
        let url = file(); let backup = url.deletingPathExtension().appendingPathExtension("single-conversation.json")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: backup) }
        try Data("{\"messages\":[],\"proposals\":[]}".utf8).write(to: url)
        let chat = session(at: url)
        XCTAssertTrue(chat.conversationHistory.isEmpty)
        chat.newConversation()
        XCTAssertTrue(session(at: url).conversationHistory.isEmpty)
    }

    func testBrokenActiveConversationIDFallsBackToSavedConversation() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = ChatMessage(role: .user, text: "保留的对话")
        let archive: [String: Any] = [
            "version": 1,
            "activeID": UUID().uuidString,
            "conversations": [[
                "version": 1,
                "activeID": UUID().uuidString,
                "messages": try JSONSerialization.jsonObject(with: JSONEncoder().encode([first])),
                "proposals": [],
                "pending": NSNull(),
                "operationID": UUID().uuidString,
                "pendingPrompt": NSNull(),
                "id": UUID().uuidString,
                "title": "保留的对话",
                "updatedAt": Date().timeIntervalSinceReferenceDate,
                "draft": ""
            ]]
        ]
        try JSONSerialization.data(withJSONObject: archive).write(to: url)
        let chat = session(at: url)
        XCTAssertEqual(chat.messages.first?.text, "保留的对话")
        XCTAssertEqual(chat.activeConversationID, chat.conversationHistory.first?.id)
    }

}
