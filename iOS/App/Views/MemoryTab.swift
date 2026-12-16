import SwiftUI

struct MemoryTab: View {
    enum Segment: String, CaseIterable, Identifiable {
        case schedule = "日程与记忆"
        case dict = "词典"
        case style = "文风"
        var id: String { rawValue }
    }

    @EnvironmentObject var store: AppStore
    @EnvironmentObject var memory: MemoryService
    @EnvironmentObject var learning: IOSLearningEngine

    @State private var segment: Segment = .schedule
    @State private var newFact = ""
    @State private var newWord = ""
    @State private var newNote = ""
    @State private var newSnippetTrigger = ""
    @State private var newSnippetExpansion = ""
    @State private var dictFilter = 0 // 0 全部, 1 自动学到, 2 手动

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("记忆分类", selection: $segment) {
                    ForEach(Segment.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.systemGroupedBackground))

                switch segment {
                case .schedule:
                    scheduleView
                case .dict:
                    dictionaryView
                case .style:
                    styleView
                }
            }
            .navigationTitle("记忆")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: - 日程与记忆
    private var scheduleView: some View {
        List {
            Section {
                Toggle("自动同步日历与提醒事项", isOn: $store.settings.autoMemorySchedule)
                HStack {
                    Label("系统日历", systemImage: "calendar")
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
                    Label("系统提醒事项", systemImage: "checklist")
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

    // MARK: - 词典
    private var filteredDict: [DictWord] {
        switch dictFilter {
        case 1: return store.dictionary.filter { $0.autoLearned }
        case 2: return store.dictionary.filter { !$0.autoLearned }
        default: return store.dictionary
        }
    }

    private var dictionaryView: some View {
        List {
            Section("语音快捷短语（说触发词 0ms 秒展开）") {
                TextField("触发词（如：我的邮箱）", text: $newSnippetTrigger)
                TextField("展开内容（邮箱、地址、常用模板…）", text: $newSnippetExpansion, axis: .vertical)
                    .lineLimit(1...3)
                Button("添加快捷短语") {
                    if store.upsertSnippet(trigger: newSnippetTrigger, expansion: newSnippetExpansion) {
                        newSnippetTrigger = ""
                        newSnippetExpansion = ""
                    }
                }
                .disabled(newSnippetTrigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || newSnippetExpansion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                ForEach(store.snippets) { s in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.trigger).font(.system(size: 14, weight: .semibold))
                        Text(s.expansion).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                .onDelete { offsets in
                    store.snippets.remove(atOffsets: offsets)
                }
            }

            Section("添加专有名词") {
                TextField("正确写法（如 noType、DeepSeek）", text: $newWord)
                TextField("常被听错成（可选，如 诺泰普）", text: $newNote)
                Button("加入个人词典") {
                    if store.upsertDictionaryWord(newWord, note: newNote, autoLearned: false) {
                        newWord = ""
                        newNote = ""
                    }
                }
                .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section {
                Picker("筛选", selection: $dictFilter) {
                    Text("全部").tag(0)
                    Text("自动学到").tag(1)
                    Text("手动添加").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Section("词条（\(filteredDict.count)）") {
                if filteredDict.isEmpty {
                    Text("在历史里「纠正并学习」会自动收录专有名词，或直接在上方手动添加。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredDict) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.word).font(.system(size: 15, weight: .medium))
                                if !item.note.isEmpty {
                                    Text("常听成：\(item.note)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if item.autoLearned {
                                Text("自动")
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { filteredDict[$0].id }
                        store.dictionary.removeAll { ids.contains($0.id) }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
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
