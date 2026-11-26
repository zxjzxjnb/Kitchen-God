import SwiftUI

/// Hands a question from a kitchen page to 灶王爷 and brings the chat forward.
struct AskAgentAction {
    var perform: (String) -> Void = { _ in }

    func callAsFunction(_ prompt: String) { perform(prompt) }
}

extension EnvironmentValues {
    @Entry var askAgent = AskAgentAction()
}

struct ContentView: View {
    @Environment(KitchenStore.self) private var store
    @State private var selectedTab: AppTab = .chat
    @State private var kitchenPath: [KitchenRoute] = []
    @State private var chat = ChatSession()

    init() {
        #if DEBUG
        // The same fixtures as the canvas previews, for simulator layout review.
        if let value = ProcessInfo.processInfo.environment["KITCHEN_CHAT_PREVIEW"],
           let scenario = ChatSession.PreviewScenario(rawValue: value) {
            _chat = State(initialValue: ChatSession.preview(scenario))
        }
        // Opens the kitchen tab, optionally on one page: "kitchen", "mealPlan", "shopping", "inventory", "budget".
        if let value = ProcessInfo.processInfo.environment["KITCHEN_START_ROUTE"] {
            _selectedTab = State(initialValue: .kitchen)
            _kitchenPath = State(initialValue: KitchenRoute(rawValue: value).map { [$0] } ?? [])
        }
        #endif
    }

    /// Food that is expired, stale or due today: the reason to leave the chat for the kitchen.
    private var urgentCount: Int {
        KitchenBrief.attentionItems(store: store).filter { $0.status.level == .danger }.count
    }

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                Tab(AppTab.chat.title, systemImage: AppTab.chat.symbolName, value: .chat) {
                    NavigationStack {
                        ChatPage(session: chat) { route in
                            kitchenPath = [route]
                            selectedTab = .kitchen
                        }
                    }
                }

                Tab(AppTab.kitchen.title, systemImage: AppTab.kitchen.symbolName, value: .kitchen) {
                    NavigationStack(path: $kitchenPath) {
                        HomePage()
                            .navigationDestination(for: KitchenRoute.self) { route in
                                switch route {
                                case .mealPlan: MealPlanPage()
                                case .shopping: ShoppingPage()
                                case .inventory: InventoryPage()
                                case .budget: BudgetPage()
                                }
                            }
                    }
                }
                .badge(urgentCount)
            }
            .environment(\.askAgent, AskAgentAction { prompt in
                chat.ask(prompt)
                selectedTab = .chat
            })

            if let message = store.toastMessage {
                ToastView(message: message, kind: store.toastKind)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 8)
            }
        }
        .task {
            #if DEBUG
            let preview = ProcessInfo.processInfo.environment["KITCHEN_CHAT_PREVIEW"]
            // "proposal" and "pending" show the live agent's cards on this kitchen's data.
            if preview == "proposal" || preview == "pending" {
                chat.loadProposalPreview(store: store, withPendingChange: preview == "pending")
                return
            }
            if preview != nil { return }
            #endif
            chat.connect(store: store)
        }
        .tint(KitchenTheme.brandForeground)
        #if DEBUG
        .modifier(ReviewSheetModifier())
        #endif
        .sensoryFeedback(trigger: store.toastMessage) { _, newValue in
            guard newValue != nil else { return nil }
            switch store.toastKind {
            case .success: return .success
            case .warning: return .warning
            case .error:   return .error
            case .info:    return nil
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(KitchenStore(inMemory: true))
}
