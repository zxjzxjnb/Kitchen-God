import SwiftUI

struct AgentConversationCards: View {
    @Bindable var session: ChatSession
    @Bindable var runtime: DietAgentRuntime

    /// Only the newest change can still be undone; older ones live on in the transcript.
    private var undoableReceipt: ActionReceipt? {
        runtime.store.agentState.receipts.last.flatMap { $0.undone ? nil : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.lg) {
            ForEach(runtime.proposals) { proposal in
                proposalCard(proposal)
            }
            if let change = runtime.pending {
                pendingCard(change)
            }
            if let receipt = undoableReceipt {
                HStack(alignment: .firstTextBaseline, spacing: KitchenTheme.Spacing.md) {
                    Text(receipt.summary)
                        .font(.footnote)
                        .foregroundStyle(KitchenTheme.textSecondary)
                    Spacer(minLength: 0)
                    Button("撤销") { session.undo(receipt.id) }
                        .font(.footnote.weight(.medium))
                        .disabled(session.phase == .waiting)
                }
                .padding(.horizontal, KitchenTheme.Spacing.lg)
            }
        }
    }

    // MARK: - Proposal

    private func proposalCard(_ proposal: MealProposal) -> some View {
        let evaluation = runtime.evaluations[proposal.id]
        let meta = [proposal.servings.map { "\($0) 人份" }, proposal.minutes.map { "约 \($0) 分钟" }]
            .compactMap { $0 }
            .joined(separator: " · ")
        let mixed = proposal.source?.kind != .curated && proposal.dishes.contains { $0.source?.kind == .curated }

        return VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            if proposal.dishes.count == 1, let art = proposal.dishes.first?.printAsset {
                KitchenPrint(asset: art)
                    .aspectRatio(2.65, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: KitchenTheme.Spacing.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(proposal.title).font(KitchenType.title(23, relativeTo: .title2))
                    Spacer()
                    Text(proposal.source?.label ?? "手动安排")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(proposal.source?.kind == .modelDraft ? KitchenTheme.warning : KitchenTheme.textSecondary)
                }
                if !meta.isEmpty {
                    Text(meta)
                        .font(.subheadline)
                        .foregroundStyle(KitchenTheme.textSecondary)
                }
            }

            if let dish = proposal.dishes.first, proposal.dishes.count == 1 {
                // The card title already names the only dish: show what goes in it, fold the steps.
                VStack(alignment: .leading, spacing: KitchenTheme.Spacing.xs) {
                    ingredientLines(dish)
                    DisclosureGroup("做法") {
                        Text(dish.steps)
                            .lineSpacing(4)
                            .foregroundStyle(KitchenTheme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, KitchenTheme.Spacing.xs)
                    }
                    .foregroundStyle(KitchenTheme.textSecondary)
                }
                .font(.subheadline)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(proposal.dishes) { dish in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: KitchenTheme.Spacing.sm) {
                                ingredientLines(dish)
                                Text(dish.steps)
                                    .lineSpacing(4)
                            }
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, KitchenTheme.Spacing.sm)
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(dish.name)
                                    .foregroundStyle(KitchenTheme.textPrimary)
                                if mixed {
                                    Text(dish.source?.kind == .curated ? "内置" : "草案")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(dish.source?.kind == .curated ? KitchenTheme.textSecondary : KitchenTheme.warning)
                                }
                            }
                            .frame(minHeight: 36)
                        }
                    }
                }
            }

            if let evaluation {
                Divider()
                evaluationSummary(evaluation)
                if evaluation.status == .checked {
                    scheduleMenu(proposal, evaluation: evaluation)
                }
            }
        }
        .cardStyle()
    }

    @ViewBuilder
    private func ingredientLines(_ dish: MealDish) -> some View {
        Text(dish.ingredients.map { "\($0.name) \($0.quantity.cleanString)\($0.unit)" }.joined(separator: "、"))
            .foregroundStyle(KitchenTheme.textPrimary)
        if let pantry = dish.pantry, !pantry.isEmpty {
            Text("常备 " + pantry.joined(separator: "、"))
                .foregroundStyle(KitchenTheme.textSecondary)
        }
    }

    /// The verdict first, then only the findings that change what the user should do.
    @ViewBuilder
    private func evaluationSummary(_ evaluation: MealEvaluation) -> some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.xs) {
            switch evaluation.status {
            case .blocked:
                Text("与家庭忌口冲突")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KitchenTheme.danger)
            case .incomplete:
                Text("食材信息待核对")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KitchenTheme.warning)
            case .checked:
                if evaluation.missing.isEmpty {
                    Label("库存够做", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                } else {
                    Text("待购 " + evaluation.missing.map { "\($0.name) \($0.quantity.cleanString)\($0.unit)" }.joined(separator: "、"))
                        .font(.subheadline.weight(.semibold))
                    Text("约 \(evaluation.estimatedCost.currencyText)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(KitchenTheme.textSecondary)
                }
            }
            ForEach(evaluation.notableFindings, id: \.self) { finding in
                Text(finding)
                    .font(.footnote)
                    .foregroundStyle(KitchenTheme.textSecondary)
            }
            if !evaluation.routineFindings.isEmpty {
                DisclosureGroup("检查说明") {
                    Text(evaluation.routineFindings.joined(separator: "\n"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.footnote)
                .foregroundStyle(KitchenTheme.textSecondary)
                .tint(KitchenTheme.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Puts the proposal on the menu without typing; the change still waits on the confirmation card.
    private func scheduleMenu(_ proposal: MealProposal, evaluation: MealEvaluation) -> some View {
        Menu {
            ForEach(KitchenBrief.upcomingTargets()) { target in
                let replaced = KitchenBrief.plannedDish(target, store: runtime.store)
                Button(KitchenBrief.label(for: target) + (replaced.map { " · 替换\($0)" } ?? "")) {
                    session.schedule(proposal.id, date: target.dateKey, slot: target.slot, addShopping: !evaluation.missing.isEmpty)
                }
            }
        } label: {
            // What gets bought is spelled out on the confirmation card, which holds the one filled button.
            Text("安排")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(KitchenTheme.brandCrimson)
        .disabled(session.phase == .waiting)
    }

    // MARK: - Pending change

    private func pendingCard(_ change: KitchenChange) -> some View {
        VStack(alignment: .leading, spacing: KitchenTheme.Spacing.md) {
            Text(change.summary)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if let profile = change.profile, change.kind == .profile {
                profileChanges(from: runtime.store.agentState.profile, to: profile)
            }
            if let proposal = change.proposal {
                DisclosureGroup("核对餐单明细") {
                    VStack(alignment: .leading, spacing: KitchenTheme.Spacing.sm) {
                        ForEach(proposal.dishes) { dish in
                            Text(dish.name + "：" + dish.ingredients.map {
                                "\($0.name) \($0.quantity.cleanString)\($0.unit)"
                            }.joined(separator: "、"))
                            Text(dish.steps)
                                .foregroundStyle(KitchenTheme.textSecondary)
                        }
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.subheadline)
                .tint(KitchenTheme.textSecondary)
            }
            HStack(spacing: KitchenTheme.Spacing.sm) {
                Button { session.confirmPending(change.id) } label: {
                    Text("确认").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(KitchenTheme.brandCrimson)
                Button { session.dismissPending(change.id) } label: {
                    Text("取消").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.semibold))
            .buttonBorderShape(.capsule)
            .disabled(session.phase == .waiting)
        }
        .cardStyle()
        .overlay {
            RoundedRectangle(cornerRadius: KitchenTheme.cardRadius, style: .continuous)
                .strokeBorder(KitchenTheme.brandCrimson.opacity(0.35), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func profileChanges(from old: HouseholdProfile, to new: HouseholdProfile) -> some View {
        let removed = old.exclusions.filter { !new.exclusions.contains($0) }
        if !removed.isEmpty {
            Text("将移除忌口：" + removed.joined(separator: "、"))
                .foregroundStyle(KitchenTheme.danger)
                .font(.footnote.weight(.semibold))
        }
        profileChange("忌口", from: list(old.exclusions), to: list(new.exclusions))
        profileChange("口味偏好", from: list(old.preferences), to: list(new.preferences))
        profileChange("厨具", from: list(old.equipment), to: list(new.equipment))
        profileChange("默认人数", from: number(old.servings), to: number(new.servings))
        profileChange("常用时间（分钟）", from: number(old.minutes), to: number(new.minutes))
    }

    @ViewBuilder
    private func profileChange(_ label: String, from old: String, to new: String) -> some View {
        if old != new { Text("\(label)：\(old) → \(new)").font(.footnote) }
    }

    private func number(_ value: Int?) -> String {
        value.map(String.init) ?? "未设置"
    }

    private func list(_ entries: [String]) -> String {
        entries.isEmpty ? "无" : entries.joined(separator: "、")
    }
}
