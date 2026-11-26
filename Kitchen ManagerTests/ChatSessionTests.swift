import XCTest
@testable import Kitchen_Manager

@MainActor
final class ChatSessionTests: XCTestCase {
    func testBlankInputAndRepeatedSendDoNotCreateExtraRequests() async {
        var requests = 0
        var reply: CheckedContinuation<ChatMessage, Error>?
        let session = ChatSession { _ in
            requests += 1
            return try await withCheckedThrowingContinuation { reply = $0 }
        }
        session.draft = " \n "
        session.send()
        XCTAssertTrue(session.messages.isEmpty)

        session.draft = "  今晚吃什么  "
        session.send()
        await eventually { reply != nil }
        session.draft = "第二条草稿"
        session.send()

        XCTAssertEqual(requests, 1)
        XCTAssertEqual(session.messages.map(\.text), ["今晚吃什么"])
        XCTAssertEqual(session.draft, "第二条草稿")
        reply?.resume(returning: ChatMessage(role: .assistant, text: "示例回复"))
        await eventually { session.phase == .idle }
        XCTAssertEqual(session.messages.count, 2)
        XCTAssertEqual(session.draft, "第二条草稿")
    }

    func testNewConversationRejectsAnOldReplyEvenIfResponderIgnoresCancellation() async {
        var replies: [String: CheckedContinuation<ChatMessage, Error>] = [:]
        let oldReturned = expectation(description: "Old responder returned")
        let session = ChatSession { prompt in
            let result = try await withCheckedThrowingContinuation { replies[prompt] = $0 }
            if prompt == "旧问题" { oldReturned.fulfill() }
            return result
        }
        session.draft = "旧问题"
        session.send()
        await eventually { replies["旧问题"] != nil }
        session.newConversation()
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertTrue(session.draft.isEmpty)
        XCTAssertEqual(session.phase, .idle)

        session.draft = "新问题"
        session.send()
        await eventually { replies["新问题"] != nil }
        replies["新问题"]?.resume(returning: ChatMessage(role: .assistant, text: "新回复"))
        await eventually { session.phase == .idle }
        replies["旧问题"]?.resume(returning: ChatMessage(role: .assistant, text: "迟到的旧回复"))
        await fulfillment(of: [oldReturned], timeout: 1)
        await Task.yield()
        XCTAssertEqual(session.messages.map(\.text), ["新问题", "新回复"])
    }

    func testRetryKeepsTheOriginalMessageAndDraft() async {
        enum Failure: Error { case example }
        var attempts = 0
        let session = ChatSession { _ in
            attempts += 1
            if attempts == 1 { throw Failure.example }
            return ChatMessage(role: .assistant, text: "重试成功")
        }
        session.draft = "今晚吃什么"
        session.send()
        await eventually { session.phase == .failed }
        session.draft = "还没发送的草稿"
        session.retry()
        session.retry()
        await eventually { session.phase == .idle }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(session.messages.map(\.text), ["今晚吃什么", "重试成功"])
        XCTAssertEqual(session.draft, "还没发送的草稿")
    }

    func testLocalExamplesExposeNavigationWithoutKitchenMutations() async throws {
        let dinner = try await ChatSession.demoReply(to: "今晚吃什么")
        let expiring = try await ChatSession.demoReply(to: "哪些食材先吃")
        let unsupported = try await ChatSession.demoReply(to: "把鸡蛋加入购物清单")
        XCTAssertEqual(dinner.dish?.destination, .mealPlan)
        XCTAssertEqual(expiring.dish?.destination, .shopping)
        XCTAssertTrue(expiring.text.contains("示例食材"))
        XCTAssertNil(unsupported.dish)
        XCTAssertTrue(unsupported.text.contains("演示"))
    }

    func testNewConversationClearsExpandedCardsAndFailure() async {
        enum Failure: Error { case example }
        let session = ChatSession { _ in throw Failure.example }
        session.draft = "今晚吃什么"
        session.send()
        await eventually { session.phase == .failed }
        session.draft = "草稿"
        session.toggleDish(UUID())
        session.newConversation()
        XCTAssertTrue(session.expandedDishIDs.isEmpty)
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertTrue(session.draft.isEmpty)
        XCTAssertEqual(session.phase, .idle)
        session.retry()
        XCTAssertEqual(session.phase, .idle)
    }

    private func eventually(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for chat state", file: file, line: line)
    }
    func testConfirmationRequiresExactTextAndBindsButtonToPendingChange() throws {
        let store = KitchenStore(inMemory: true)
        let session = ChatSession()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        session.connect(store: store, archiveURL: url)
        let runtime = try XCTUnwrap(session.runtime)
        let profile = HouseholdProfile(preferences: ["清淡"])
        let command = try runtime.executor.prepare(KitchenChange(id: UUID(), kind: .profile, profile: profile))
        runtime.pending = command

        session.confirmPending(UUID())
        XCTAssertEqual(runtime.pending?.id, command.id)
        XCTAssertTrue(store.agentState.receipts.isEmpty)

        session.draft = "确认取消这次变更"
        session.send()
        XCTAssertNil(runtime.pending)
        XCTAssertTrue(store.agentState.receipts.isEmpty)
        session.cancel()

        runtime.pending = command
        session.draft = "确认变更"
        session.send()
        XCTAssertEqual(store.agentState.receipts.map(\.id), [command.id])
        XCTAssertEqual(store.agentState.profile.preferences, ["清淡"])
    }
}
