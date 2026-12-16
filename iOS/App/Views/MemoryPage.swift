import SwiftUI

struct MemoryPage: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var memory: MemoryService
    @State private var newFact = ""

    var body: some View {
        scheduleView.scrollContentBackground(.hidden).background(Theme.page).tint(Theme.ink)
            .navigationTitle("日程与记忆").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
    }

    // MARK: - 日程与记忆
    private var scheduleView: some View {
        List {
            Section {
                Toggle("自动同步日历与提醒事项", isOn: $store.settings.autoMemorySchedule)
                HStack {
                    Label("日历", systemImage: "calendar")
                    Spacer()
                    if memory.calendarAuthorized {
                        Text("已授权").font(.system(size: 13)).foregroundStyle(.green)
                    } else {
                        Button("授权") {
                            Task { _ = await memory.requestCalendarAccess() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                HStack {
                    Label("提醒事项", systemImage: "checklist")
                    Spacer()
                    if memory.reminderAuthorized {
                        Text("已授权").font(.system(size: 13)).foregroundStyle(.green)
                    } else {
                        Button("授权") {
                            Task { _ = await memory.requestReminderAccess() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } footer: {
                Text("口述「明天下午三点去西湖」自动写进 iPhone 日历；随后说「明天不去了」自动帮你取消，并可随时一键恢复。")
            }

            Section("自动执行记录（\(store.memoryActions.count)）") {
                if store.memoryActions.isEmpty {
                    Text("当你随口提到行程、提醒或取消计划时，会自动同步并记录在这里。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.memoryActions) { act in
                        HStack(spacing: 12) {
                            Image(systemName: act.kind.icon)
                                .foregroundStyle(act.undone ? Color.secondary : (act.kind == .cancelledEvent ? Color.orange : Color.primary))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(act.title)
                                        .font(.system(size: 14, weight: .medium))
                                        .strikethrough(act.undone)
                                    Text(act.kind.label)
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                }
                                if !act.detail.isEmpty {
                                    Text(act.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                                if !act.sourceQuote.isEmpty {
                                    Text("「\(act.sourceQuote)」")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            if !act.undone && act.kind != .updatedEvent {
                                Button(act.kind == .cancelledEvent ? "恢复" : "撤销") {
                                    memory.undo(act)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { offsets in
                        store.memoryActions.remove(atOffsets: offsets)
                    }
                }
            }

            Section("关于你的长期记忆（\(store.personalFacts.count)）") {
                HStack {
                    TextField("手动记住一条偏好或事实…", text: $newFact)
                    Button("添加") {
                        let f = newFact.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !f.isEmpty else { return }
                        store.personalFacts.insert(PersonalFact(fact: f, category: "手动"), at: 0)
                        newFact = ""
                    }
                    .disabled(newFact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                ForEach(store.personalFacts) { fact in
                    HStack {
                        Text(fact.fact).font(.system(size: 14))
                        Spacer()
                        Text(fact.category)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    store.personalFacts.remove(atOffsets: offsets)
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

struct StylePage: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var learning: IOSLearningEngine

    var body: some View {
        styleView.scrollContentBackground(.hidden).background(Theme.page).tint(Theme.ink)
            .navigationTitle("我的文风").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
    }

    // MARK: - 文风
    private var styleView: some View {
        List {
            Section("整体语气") {
                Picker("语气预设", selection: $store.styleProfile.tone) {
                    ForEach(TonePreset.allCases) { tone in
                        Text(tone.rawValue).tag(tone)
                    }
                }
                TextField("自定义偏好（如：微信聊天句末不加句号）", text: $store.styleProfile.customGlobalRule, axis: .vertical)
                    .lineLimit(2...4)
            }

            Section {
                if store.styleProfile.globalRules.isEmpty {
                    Text("在历史里累计纠正 3 次以上后，noType 会自动提炼你的个人表达习惯。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.styleProfile.globalRules.enumerated()), id: \.offset) { _, rule in
                        Label(rule, systemImage: "sparkle")
                            .font(.system(size: 14))
                    }
                    .onDelete { offsets in
                        store.styleProfile.globalRules.remove(atOffsets: offsets)
                    }
                }

                Button {
                    Task { await learning.analyzeStyleNow() }
                } label: {
                    HStack {
                        Text(learning.isAnalyzingStyle ? "正在提炼…" : "立即从样本提炼文风（\(store.styleProfile.samples.count) 条样本）")
                        Spacer()
                        if learning.isAnalyzingStyle { ProgressView() }
                    }
                }
                .disabled(learning.isAnalyzingStyle || store.styleProfile.samples.isEmpty)
            } header: {
                Text("AI 自动学到的习惯")
            }
        }
        .listStyle(.insetGrouped)
    }
}
