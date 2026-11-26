import SwiftUI

struct SettingsSheet: View {
    var memoryOnly = false
    @Environment(\.dismiss) private var dismiss
    @Environment(KitchenStore.self) private var store

    @State private var apiKey: String = ""
    @State private var baseURL: String = ""
    @State private var transport: AgentTransport = .nativeTools
    @State private var allowsModelDrafts = true
    @State private var model: String = ""

    @State private var servings = ""
    @State private var minutes = ""
    @State private var exclusions = ""
    @State private var preferences = ""
    @State private var equipment = ""
    @State private var hydrationGoal = ""
    @State private var saveError: String?
    private func list(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",，、\n")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func profileRow(
        _ title: String, text: Binding<String>, placeholder: String,
        suffix: String? = nil, keyboard: UIKeyboardType = .default
    ) -> some View {
        LabeledContent(title) {
            HStack(spacing: KitchenTheme.Spacing.xs) {
                TextField(placeholder, text: text)
                    .keyboardType(keyboard)
                    .multilineTextAlignment(.trailing)
                if let suffix {
                    Text(suffix).foregroundStyle(KitchenTheme.textSecondary)
                }
            }
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                if !memoryOnly {
                Section {
                    LabeledContent("API Key") {
                        SecureField("sk-…", text: $apiKey)
                            .textContentType(.password)
                    }
                    LabeledContent("Base URL") {
                        TextField("https://api.openai.com/v1", text: $baseURL)
                            .keyboardType(.URL)
                    }
                    Picker("工具协议", selection: $transport) {
                        Text("原生工具调用").tag(AgentTransport.nativeTools)
                        Text("结构化 JSON").tag(AgentTransport.structuredJSON)
                    }
                    LabeledContent("Model") {
                        TextField("gpt-4o-mini", text: $model)
                    }
                } footer: {
                    Text("API Key 保存在钥匙串中。对话会向所配置的模型服务发送相关厨房数据和偏好。不会自动更换模型。")
                }
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .multilineTextAlignment(.trailing)

                Section {
                    LabeledContent("角色") {
                        Text(AgentHarness.default.persona.tagline)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("菜谱来源") {
                        Text("内置菜谱库 \(RecipeLibrary.recipes.count) 道")
                            .foregroundStyle(.secondary)
                    }
                    Toggle("允许模型草案", isOn: $allowsModelDrafts)
                    LabeledContent("工具") {
                        Text("白名单 \(AgentHarness.default.allowedTools.count) 项")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("灶王爷规则")
                } footer: {
                    Text(allowsModelDrafts
                         ? "优先使用内置菜谱；库里没有的菜才由模型起草，并标为模型草案。所有餐单都会检查食材、忌口、单位和预算。"
                         : "只使用内置菜谱；库里没有的菜，灶王爷会直接说明并推荐相近的菜。所有餐单都会检查食材、忌口、单位和预算。")
                }
                }
                // Labels stay visible once a value is typed; a placeholder alone would not say what "2" means.
                Section {
                    profileRow("用餐人数", text: $servings, placeholder: "未设置", keyboard: .numberPad)
                    profileRow("做饭时间", text: $minutes, placeholder: "未设置", suffix: "分钟", keyboard: .numberPad)
                    profileRow("忌口", text: $exclusions, placeholder: "香菜、花生")
                    profileRow("口味偏好", text: $preferences, placeholder: "清淡、少油")
                    profileRow("厨具", text: $equipment, placeholder: "空气炸锅、砂锅")
                } header: {
                    Text("家庭档案")
                } footer: {
                    Text("临时要求可直接在对话中说明，不必修改长期档案。")
                }
                if !memoryOnly {
                    Section {
                        profileRow("每日饮水", text: $hydrationGoal, placeholder: "2000", suffix: "ml", keyboard: .numberPad)
                    }
                }
                if let saveError { Text(saveError).foregroundStyle(KitchenTheme.danger) }
            }
            .navigationTitle(memoryOnly ? "编辑饮食记忆" : "设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if (!servings.isEmpty && !(Int(servings).map { (1...30).contains($0) } ?? false)) || (!minutes.isEmpty && !(Int(minutes).map { $0 > 0 } ?? false)) {
                            saveError = "请输入有效人数和分钟数"; return
                        }
                        let goal = Int(hydrationGoal)
                        if !memoryOnly, !hydrationGoal.isEmpty, !(goal.map { (250...10_000).contains($0) } ?? false) {
                            saveError = "每日饮水请填 250 到 10000 ml"; return
                        }
                        do {
                            try store.atomicAgentWrite {
                                store.agentState.transport = transport
                                store.agentState.allowsModelDrafts = allowsModelDrafts
                                store.agentState.profile = HouseholdProfile(servings: Int(servings), exclusions: list(exclusions), preferences: list(preferences), equipment: list(equipment), minutes: Int(minutes), sourceMessage: "家庭档案设置", updatedAt: Date())
                            }
                            if !memoryOnly {
                            store.aiApiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                            store.aiBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            store.aiModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let goal { store.hydrationState.dailyGoalML = goal }
                            }
                            dismiss()
                        } catch { saveError = error.localizedDescription }
                    }
                }
            }
            .onAppear {
                let profile = store.agentState.profile
                servings = profile.servings.map(String.init) ?? ""
                minutes = profile.minutes.map(String.init) ?? ""
                exclusions = profile.exclusions.joined(separator: "、")
                preferences = profile.preferences.joined(separator: "、")
                equipment = profile.equipment.joined(separator: "、")
                transport = store.agentState.transport
                allowsModelDrafts = store.agentState.allowsModelDrafts ?? true
                hydrationGoal = String(store.hydrationState.dailyGoalML)
                apiKey = store.aiApiKey
                baseURL = store.aiBaseURL
                model = store.aiModel
            }
        }
    }
}
