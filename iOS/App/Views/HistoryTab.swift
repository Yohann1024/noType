import SwiftUI

struct HistoryTab: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var coordinator: DictationCoordinator
    @EnvironmentObject var learning: IOSLearningEngine

    @State private var query = ""
    @State private var filterMode: InputMode? = nil
    @State private var editingItem: HistoryItem? = nil

    private var filtered: [HistoryItem] {
        store.history.filter { item in
            if let fm = filterMode, item.mode != fm { return false }
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.isEmpty { return true }
            return item.text.localizedCaseInsensitiveContains(q)
                || item.raw.localizedCaseInsensitiveContains(q)
                || (item.correctedText?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            filterChip(title: "全部", active: filterMode == nil) { filterMode = nil }
                            ForEach(InputMode.allCases) { m in
                                filterChip(title: m.title, active: filterMode == m) { filterMode = m }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                if filtered.isEmpty {
                    ContentUnavailableView(
                        "暂无记录",
                        systemImage: "waveform",
                        description: Text("在首页或 noType 键盘里说完话，历史记录会保存在这里")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(filtered) { item in
                        historyRow(item)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    store.history.removeAll { $0.id == item.id }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $query, prompt: "搜索历史内容")
            .navigationTitle("历史")
            .toolbar {
                if !store.history.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空", role: .destructive) {
                            store.history.removeAll()
                        }
                        .font(.system(size: 14))
                    }
                }
            }
            .sheet(item: $editingItem) { item in
                CorrectionSheet(item: item) { corrected in
                    Task {
                        let learned = await learning.processCorrection(
                            historyId: item.id,
                            raw: item.raw,
                            before: item.text,
                            after: corrected
                        )
                        if !learned.isEmpty {
                            coordinator.showToast("已记住新词：\(learned.joined(separator: "、"))")
                        } else {
                            coordinator.showToast("已保存纠正并记录文风偏好")
                        }
                    }
                }
                .presentationDetents([.medium])
            }
        }
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color(.systemBackground) : .primary)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(active ? Color.primary : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        let displayText = item.correctedText ?? item.text
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(item.mode.title)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                Text(Self.fmtTime(item.date))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if item.duration > 0 {
                    Text(String(format: "%.1fs", item.duration))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if item.correctedText != nil {
                    Text("已纠正")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.green)
                }
            }

            Text(displayText)
                .font(.system(size: 15))
                .foregroundStyle(.primary)
                .textSelection(.enabled)

            if let learned = item.learnedWords, !learned.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10))
                    Text("已自动学到：\(learned.joined(separator: "、"))")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                Button {
                    UIPasteboard.general.string = displayText
                    coordinator.showToast("已复制")
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderless)

                Button {
                    editingItem = item
                } label: {
                    Label("纠正并学习", systemImage: "pencil")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderless)
            }
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    private static func fmtTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M/d HH:mm"
        return f.string(from: d)
    }
}

private struct CorrectionSheet: View {
    let item: HistoryItem
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String

    init(item: HistoryItem, onSave: @escaping (String) -> Void) {
        self.item = item
        self.onSave = onSave
        _draft = State(initialValue: item.correctedText ?? item.text)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("改成你想要的表达，noType 会自动提取专有名词进词典并学习你的文风。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                TextEditor(text: $draft)
                    .font(.system(size: 15))
                    .padding(10)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(minHeight: 130)

                if !item.raw.isEmpty && item.raw != item.text {
                    Text("语音原话：\(item.raw)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(18)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("纠正并学习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存学习") {
                        onSave(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
