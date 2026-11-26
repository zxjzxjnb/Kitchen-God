import SwiftUI

struct ChatPage: View {
    @Bindable var session: ChatSession
    let openKitchen: (KitchenRoute) -> Void

    @Environment(KitchenStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var inputFocused: Bool
    @State private var showingSettings = false
    @State private var showingHistory = false
    @State private var showingMemory = false
    @State private var showingCookbook = false

    /// The live agent cannot answer until a model key is saved.
    private var needsModelSetup: Bool {
        #if DEBUG
        // Layout review of the connected welcome page without storing a key.
        if ProcessInfo.processInfo.environment["KITCHEN_REVIEW_CONNECTED"] != nil { return false }
        #endif
        return session.runtime != nil && store.aiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Demo mode keeps its two scripted questions; the live agent asks about this kitchen, now.
    private var starters: [String] {
        session.runtime == nil ? ChatSession.starters : KitchenBrief.starters(store: store)
    }

    var body: some View {
        VStack(spacing: 0) {
            if session.messages.isEmpty {
                welcome
            } else {
                transcript
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(KitchenTheme.background)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: KitchenTheme.Spacing.md) {
                composer
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, KitchenTheme.Spacing.lg)
            .padding(.top, KitchenTheme.Spacing.md)
            .padding(.bottom, KitchenTheme.Spacing.sm)
            .frame(maxWidth: .infinity)
            .background(KitchenTheme.background)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if session.runtime == nil {
                ToolbarItem(placement: .topBarLeading) {
                    Text("演示")
                        .fixedSize()
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KitchenTheme.textSecondary)
                        .accessibilityLabel("演示模式")
                }
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItem(placement: .principal) {
                if !session.messages.isEmpty {
                    HStack(spacing: KitchenTheme.Spacing.sm) {
                        portrait(size: 28)
                        Text("灶王爷").font(.headline)
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if inputFocused {
                    Button {
                        inputFocused = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                    }
                    .accessibilityLabel("收起键盘")
                }
                chatMenu
            }
        }
        .toolbar(session.messages.isEmpty && !inputFocused ? .hidden : .visible, for: .navigationBar)
        .sheet(isPresented: $showingCookbook) { CookbookPage() }
        .sheet(isPresented: $showingSettings) { SettingsSheet() }
        .sheet(isPresented: $showingHistory) { ConversationHistorySheet(session: session) }
        .sheet(isPresented: $showingMemory) { DietaryMemorySheet() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { session.saveConversation() }
        }
        .onDisappear { inputFocused = false; session.saveConversation() }
    }

    private var chatMenu: some View {
        Menu {
            Button("新对话", systemImage: "square.and.pencil") {
                inputFocused = false
                session.newConversation()
            }
            Button("历史对话", systemImage: "clock.arrow.circlepath") {
                inputFocused = false; session.saveConversation(); showingHistory = true
            }
            Button("饮食记忆", systemImage: "brain") {
                inputFocused = false; showingMemory = true
            }
            Button("家常菜谱", systemImage: "book.pages") { showingCookbook = true }
            Divider()
            Button("设置", systemImage: "gearshape") {
                inputFocused = false
                showingSettings = true
            }
        } label: {
            if session.messages.isEmpty && !inputFocused {
                AlmanacControl(symbol: "ellipsis")
            } else {
                Image(systemName: "ellipsis")
                    .foregroundStyle(KitchenTheme.textPrimary)
                    .frame(width: 44, height: 44)
            }
        }
        .accessibilityLabel("更多")
    }

    private var welcome: some View {
        ScrollView {
            if !inputFocused {
                TimelineView(.periodic(from: .now, by: 300)) { timeline in
                    let season = FolkCalendar.snapshot(for: timeline.date)
                    VStack(alignment: .leading, spacing: 13) {
                        AlmanacHeading(title: "灶王爷") { chatMenu }
                        HStack {
                            Label(timeline.date.formatted(.dateTime.month(.wide).day().weekday(.wide)
                                .locale(Locale(identifier: "zh_CN"))), systemImage: "calendar")
                            Spacer(minLength: 6)
                            Text(season.lunarText)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KitchenTheme.textSecondary)
                        .padding(.top, 7)
                        .overlay(alignment: .top) { Rectangle().fill(KitchenTheme.rule).frame(height: 0.7) }
                        HearthAlmanac(season: season)
                            .frame(maxWidth: 440)
                            .frame(maxWidth: .infinity)
                        Text(welcomeGreeting(at: timeline.date, season: season))
                            .font(KitchenType.title(24, relativeTo: .title2))
                            .foregroundStyle(KitchenTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)

                        if needsModelSetup {
                            welcomeAction("连接模型，开始对话", symbol: "bubble.left.and.bubble.right") {
                                showingSettings = true
                            }
                            welcomeAction("翻开家常菜谱", symbol: "book.pages") { showingCookbook = true }
                        } else {
                            ForEach(Array(starters.enumerated()), id: \.element) { index, question in
                                welcomeAction(question, symbol: ["fork.knife", "carrot", "calendar"][min(index, 2)]) {
                                    session.ask(question)
                                }
                            }
                        }
                    }
                    .padding(.top, 6)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                    .frame(maxWidth: 510)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func welcomeGreeting(at date: Date, season: FolkCalendar.Snapshot) -> String {
        let greeting = AgentPersona.greeting(at: date, season: season)
        guard greeting.count > 13, let comma = greeting.lastIndex(of: "，") else { return greeting }
        return String(greeting[...comma]) + "\n" + greeting[greeting.index(after: comma)...]
    }

    private func welcomeAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .frame(width: 23)
                    .foregroundStyle(KitchenTheme.brandForeground)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(KitchenTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(KitchenTheme.textSecondary)
            }
            .padding(.horizontal, 3)
            .frame(minHeight: 44)
            .overlay(alignment: .bottom) { Rectangle().fill(KitchenTheme.rule).frame(height: 0.6) }
            .contentShape(Rectangle())
        }
        .buttonStyle(KitchenPressStyle())
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: KitchenTheme.Spacing.sm) {
            TextField("消息", text: $session.draft, prompt: Text("和灶王爷说说…").foregroundStyle(KitchenTheme.textSecondary), axis: .vertical)
                .font(.body)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.leading, KitchenTheme.Spacing.md)
                .padding(.vertical, KitchenTheme.Spacing.md)
                .accessibilityLabel("消息")
                .accessibilityIdentifier("chat.composer")

            // While 灶王爷 is replying, the send button is the stop button: same spot, under the thumb.
            let isWaiting = session.phase == .waiting
            let isActive = isWaiting || session.canSend
            Button {
                if isWaiting {
                    session.cancel()
                } else if needsModelSetup {
                    inputFocused = false
                    showingSettings = true
                } else {
                    session.send()
                    inputFocused = false
                }
            } label: {
                Image(systemName: isWaiting ? "stop.fill" : "arrow.up")
                    .font(isWaiting ? .footnote.weight(.semibold) : .body.weight(.semibold))
                    .foregroundStyle(isActive ? .white : KitchenTheme.textTertiary)
                    .frame(width: 44, height: 44)
                    .background(isActive ? KitchenTheme.brandCrimson : Color(.tertiarySystemFill), in: Circle())
            }
            .buttonStyle(KitchenPressStyle())
            .disabled(!isActive)
            .accessibilityLabel(isWaiting ? "停止" : "发送")
            .accessibilityIdentifier("chat.send")
            .padding(4)
        }
        .background(KitchenTheme.surface, in: RoundedRectangle(cornerRadius: KitchenTheme.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: KitchenTheme.cardRadius)
                .strokeBorder(Color(.separator).opacity(0.25), lineWidth: 0.5)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: KitchenTheme.Spacing.xl) {
                    ForEach(session.messages) { message in
                        messageRow(message)
                            .id(message.id)
                    }
                    if let runtime = session.runtime {
                        AgentConversationCards(session: session, runtime: runtime)
                    }
                    switch session.phase {
                    case .waiting:
                        HStack(spacing: KitchenTheme.Spacing.sm) {
                            ProgressView()
                                .tint(KitchenTheme.textSecondary)
                            Text(session.runtime?.stage.title ?? "琢磨中…")
                                .font(.subheadline)
                                .foregroundStyle(KitchenTheme.textSecondary)
                        }
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("灶王爷正在回复")
                    case .failed:
                        failureRow
                    case .idle:
                        if let error = session.errorMessage {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(KitchenTheme.danger)
                        }
                    }
                    Color.clear.frame(height: 1).id("conversation-end")
                }
                .frame(maxWidth: 640)
                .padding(KitchenTheme.Spacing.lg)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.messages.count) { _, _ in
                guard let message = session.messages.last else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo(message.id, anchor: .top)
                }
            }
            .onChange(of: session.phase) { _, phase in
                if phase != .idle { proxy.scrollTo("conversation-end", anchor: .bottom) }
            }
            // A change waiting for confirmation appears below the proposals; bring it into view.
            .onChange(of: session.runtime?.pending?.id) { _, pending in
                guard pending != nil else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo("conversation-end", anchor: .bottom)
                }
            }
            .onChange(of: session.errorMessage) { _, error in
                if error != nil { proxy.scrollTo("conversation-end", anchor: .bottom) }
            }
            .onChange(of: inputFocused) { _, focused in
                if focused { proxy.scrollTo("conversation-end", anchor: .bottom) }
            }
        }
    }

    /// What went wrong and the way out, on one row: the reason, then the fix.
    private var failureRow: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.xs) {
            Text(needsModelSetup ? "还没连接模型" : session.errorMessage ?? "灶火没接上")
                .font(.subheadline)
                .foregroundStyle(KitchenTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: KitchenTheme.Spacing.sm) {
                if needsModelSetup {
                    Button("去设置") {
                        inputFocused = false
                        showingSettings = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(KitchenTheme.brandCrimson)
                }
                Button("重试") { session.retry() }
                    .buttonStyle(.bordered)
            }
            .buttonBorderShape(.capsule)
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func messageRow(_ message: ChatMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .padding(.horizontal, KitchenTheme.Spacing.lg)
                    .padding(.vertical, KitchenTheme.Spacing.md)
                    .background(KitchenTheme.brandCream.opacity(0.55), in: RoundedRectangle(cornerRadius: 22))
            }
        } else {
            VStack(alignment: .leading, spacing: KitchenTheme.Spacing.lg) {
                if let reply = message.reply {
                    AgentReplyCard(reply: reply)
                } else {
                    Text(message.text)
                        .font(.body)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let dish = message.dish {
                    ChatDishCard(
                        dish: dish,
                        isExpanded: session.expandedDishIDs.contains(dish.id),
                        onToggle: { session.toggleDish(dish.id) },
                        onOpen: {
                            inputFocused = false
                            openKitchen(dish.destination)
                        }
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func portrait(size: CGFloat) -> some View {
        Image("HearthPrint")
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct AgentReplyCard: View {
    let reply: AgentReply

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.sm) {
            Text(reply.headline)
                .font(.headline)
                .foregroundStyle(KitchenTheme.textPrimary)
            if !reply.body.isEmpty {
                Text(reply.body)
                    .font(.body)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
            if !reply.bullets.isEmpty {
                VStack(alignment: .leading, spacing: KitchenTheme.Spacing.xs) {
                    ForEach(Array(reply.bullets.enumerated()), id: \.offset) { _, bullet in
                        Label(bullet, systemImage: "circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(KitchenTheme.textSecondary)
                            .labelStyle(CompactBulletLabelStyle())
                    }
                }
            }
            if let nextAction = reply.nextAction, !nextAction.isEmpty {
                Text("下一步 · \(nextAction)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(KitchenTheme.brandForeground)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(KitchenTheme.Spacing.lg)
        .background(KitchenTheme.surface, in: RoundedRectangle(cornerRadius: KitchenTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: KitchenTheme.cardRadius, style: .continuous)
                .strokeBorder(KitchenTheme.brandGold.opacity(0.22), lineWidth: 1)
        }
    }
}

private struct CompactBulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KitchenTheme.Spacing.sm) {
            configuration.icon
                .font(.system(size: 5))
                .foregroundStyle(KitchenTheme.brandGold)
            configuration.title
        }
    }
}

private struct ChatDishCard: View {
    let dish: ChatDish
    let isExpanded: Bool
    let onToggle: () -> Void
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            Button(action: onToggle) {
                HStack {
                    Text(dish.name).font(.headline)
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KitchenTheme.textSecondary)
                }
                .foregroundStyle(KitchenTheme.textPrimary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(dish.name)，\(isExpanded ? "收起做法" : "展开做法")")

            FlowLayout(spacing: 8) {
                ForEach(dish.ingredients, id: \.self) { ingredient in
                    Text(ingredient)
                        .font(.subheadline)
                        .foregroundStyle(KitchenTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }
            if isExpanded {
                Text(dish.steps)
                    .font(.body)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button(action: onOpen) {
                HStack {
                    Text(dish.actionTitle)
                    Spacer()
                    Image(systemName: "arrow.right")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(KitchenTheme.textPrimary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .cardStyle()
    }
}

#if DEBUG
#Preview("人物首屏") {
    NavigationStack { ChatPage(session: ChatSession(), openKitchen: { _ in }) }
        .environment(KitchenStore(inMemory: true))
}

#Preview("对话") {
    NavigationStack { ChatPage(session: .preview(.conversation), openKitchen: { _ in }) }
        .environment(KitchenStore(inMemory: true))
}

#Preview("等待") {
    NavigationStack { ChatPage(session: .preview(.waiting), openKitchen: { _ in }) }
        .environment(KitchenStore(inMemory: true))
}

#Preview("失败与重试") {
    NavigationStack { ChatPage(session: .preview(.failure), openKitchen: { _ in }) }
        .environment(KitchenStore(inMemory: true))
}

#Preview("长回复 · 大字号") {
    NavigationStack { ChatPage(session: .preview(.longReply), openKitchen: { _ in }) }
        .environment(KitchenStore(inMemory: true))
        .environment(\.dynamicTypeSize, .accessibility3)
}
#endif
