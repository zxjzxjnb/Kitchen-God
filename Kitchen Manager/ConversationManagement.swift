import SwiftUI

struct ConversationHistorySheet: View {
    @Bindable var session: ChatSession
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var renameID: UUID?
    @State private var renameTitle = ""
    @State private var deleting: ChatSession.ConversationSummary?
    private var results: [ChatSession.ConversationSummary] {
        session.conversationHistory.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        NavigationStack {
            List {
                if let error = session.errorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                if results.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "还没有历史对话" : "没有找到对话", systemImage: "bubble.left.and.bubble.right", description: Text(query.isEmpty ? "聊过的内容会保存在这里，随时可以继续。" : "试试其他标题关键词。"))
                }
                ForEach(results) { item in
                    Button {
                        session.openConversation(item.id)
                        if session.activeConversationID == item.id { dismiss() }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.title).foregroundStyle(.primary).lineLimit(2)
                                if item.id == session.activeConversationID { Text("当前").font(.caption).foregroundStyle(.secondary) }
                            }
                            Text("\(item.updatedAt.formatted(date: .abbreviated, time: .shortened)) · \(item.messageCount) 条消息")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除", role: .destructive) { deleting = item }
                        Button("重命名") { renameID = item.id; renameTitle = item.title }.tint(.blue)
                    }
                    .contextMenu {
                        Button("重命名", systemImage: "pencil") { renameID = item.id; renameTitle = item.title }
                        Button("删除对话", systemImage: "trash", role: .destructive) { deleting = item }
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索对话标题")
            .navigationTitle("历史对话")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button("新对话", systemImage: "square.and.pencil") { session.newConversation(); dismiss() }
                }
            }
            .alert("重命名对话", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
                TextField("对话标题", text: $renameTitle)
                Button("保存") { if let id = renameID { session.renameConversation(id, title: renameTitle) }; renameID = nil }
                Button("取消", role: .cancel) { renameID = nil }
            }
            .alert("删除这段对话？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("删除对话", role: .destructive) { if let item = deleting { session.deleteConversation(item.id) }; deleting = nil }
                Button("保留", role: .cancel) { deleting = nil }
            } message: { Text("聊天内容与未执行的方案会被删除。已保存的菜单、购物记录和饮食记忆会保留。") }
        }
    }
}

enum DietaryMemoryField: Equatable {
    case servings, minutes, exclusion(String), preference(String), equipment(String), all
}
extension KitchenStore {
    func forgetDietaryMemory(_ field: DietaryMemoryField) throws {
        try atomicAgentWrite {
            switch field {
            case .servings: agentState.profile.servings = nil
            case .minutes: agentState.profile.minutes = nil
            case .exclusion(let value): agentState.profile.exclusions.removeAll { $0 == value }
            case .preference(let value): agentState.profile.preferences.removeAll { $0 == value }
            case .equipment(let value): agentState.profile.equipment.removeAll { $0 == value }
            case .all: agentState.profile = HouseholdProfile()
            }
            agentState.profile.sourceMessage = "饮食记忆管理"
            agentState.profile.updatedAt = Date()
        }
    }
}
struct DietaryMemorySheet: View {
    @Environment(KitchenStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var deletion: DietaryMemoryField?
    @State private var error: String?
    private var profile: HouseholdProfile { store.agentState.profile }
    private var isEmpty: Bool {
        profile.servings == nil && profile.minutes == nil && profile.exclusions.isEmpty && profile.preferences.isEmpty && profile.equipment.isEmpty
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("灶王爷会用这些信息推荐餐单。临时要求只用于当前对话。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if isEmpty {
                    ContentUnavailableView("还没有饮食记忆", systemImage: "brain", description: Text("添加用餐人数、口味和忌口，让推荐更合心意。"))
                } else {
                    Section("用餐习惯") {
                        if let count = profile.servings { memoryRow("默认 \(count) 人用餐", field: .servings) }
                        if let minutes = profile.minutes { memoryRow("通常可用 \(minutes) 分钟", field: .minutes) }
                        ForEach(Array(Set(profile.preferences)).sorted(), id: \.self) { memoryRow($0, field: .preference($0)) }
                    }
                    if !profile.exclusions.isEmpty {
                        Section("忌口") { ForEach(Array(Set(profile.exclusions)).sorted(), id: \.self) { memoryRow($0, field: .exclusion($0)) } }
                    }
                    if !profile.equipment.isEmpty {
                        Section("可用厨具") { ForEach(Array(Set(profile.equipment)).sorted(), id: \.self) { memoryRow($0, field: .equipment($0)) } }
                    }
                    Section("档案最近更新") {
                        Text(profile.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        if !profile.sourceMessage.isEmpty { Text(profile.sourceMessage).font(.footnote).foregroundStyle(.secondary) }
                    }
                    Section {
                        Button("清空饮食记忆", role: .destructive) { deletion = .all }
                    } footer: { Text("移除后，后续推荐将不再把它作为长期偏好。历史聊天内容会保留，可在“历史对话”中单独删除。") }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("饮食记忆")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(isEmpty ? "添加" : "编辑") { editing = true } }
            }
            .sheet(isPresented: $editing) { SettingsSheet(memoryOnly: true) }
            .alert(deletion == .all ? "清空饮食记忆？" : "移除这条记忆？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } })) {
                Button(deletion == .all ? "清空记忆" : "移除记忆", role: .destructive) {
                    if let deletion { do { try store.forgetDietaryMemory(deletion) } catch { self.error = error.localizedDescription } }
                    deletion = nil
                }
                Button("保留", role: .cancel) { deletion = nil }
            } message: { Text("已保存的菜单、库存和聊天记录不受影响。") }
        }
    }
    private func memoryRow(_ title: String, field: DietaryMemoryField) -> some View {
        HStack {
            Text(title); Spacer()
            Button(role: .destructive) { deletion = field } label: { Image(systemName: "minus.circle").frame(width: 44, height: 44) }
                .buttonStyle(.borderless).accessibilityLabel("移除记忆：" + title)
        }
    }
}
