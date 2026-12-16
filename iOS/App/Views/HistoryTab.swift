import SwiftUI

struct HistoryTab: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var coordinator: DictationCoordinator
    @EnvironmentObject var learning: IOSLearningEngine

    @State private var query = ""
    @State private var filterMode: InputMode? = nil
    @State private var editingItem: HistoryItem? = nil
    @State private var confirmClear = false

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

    private var days: [(day: Date, items: [HistoryItem])] {
        Dictionary(grouping: filtered) { Calendar.current.startOfDay(for: $0.date) }
            .map { ($0.key, $0.value) }.sorted { $0.0 > $1.0 }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PageTitle(title: "历史") {
                    if !store.history.isEmpty {
                        Menu {
                            Button("全部删除", systemImage: "trash", role: .destructive) { confirmClear = true }
                        } label: {
                            Image(systemName: "ellipsis").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text).frame(width: 40, height: 40).background(Theme.fill, in: Circle())
                        }.accessibilityLabel("更多")
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(Theme.text)
                            TextField("搜索", text: $query).foregroundStyle(Theme.text)
                        }
                        .font(.system(size: 16)).padding(.horizontal, 16).frame(height: 46)
                        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1.5))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Chip(title: "全部", active: filterMode == nil) { filterMode = nil }
                                ForEach(InputMode.allCases) { m in Chip(title: m.title, active: filterMode == m) { filterMode = m } }
                            }
                        }.padding(.top, 12)
                        ForEach(days, id: \.day) { d in
                            Text(Self.dayTitle(d.day)).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.sub).padding(.top, 22).padding(.bottom, 8).padding(.leading, 4)
                            CardGroup {
                                ForEach(Array(d.items.enumerated()), id: \.element.id) { i, item in
                                    if i > 0 { CardLine() }
                                    historyRow(item)
                                }
                            }
                        }
                        if filtered.isEmpty {
                            Text(store.history.isEmpty ? "说过的话会留在这里，只存在这台手机上。" : "没有找到")
                                .font(.system(size: 15)).foregroundStyle(Theme.sub).frame(maxWidth: .infinity).padding(.top, 120)
                        }
                    }.padding(.horizontal, 18).padding(.bottom, 30)
                }.scrollDismissesKeyboard(.interactively)
            }
            .background(Theme.page).toolbar(.hidden, for: .navigationBar)
            .confirmationDialog("删除全部历史？删了找不回来。", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("全部删除", role: .destructive) { store.history.removeAll() }
            }
            .sheet(item: $editingItem) { item in
                CorrectionSheet(item: item) { corrected in
                    Task {
                        _ = await learning.processCorrection(historyId: item.id, raw: item.raw, before: item.text, after: corrected)
                        if learning.notice == nil { coordinator.showToast("已保存") }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        let text = item.correctedText ?? item.text
        return VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.system(size: 16)).foregroundStyle(Theme.text).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
            if let w = item.learnedWords, !w.isEmpty { Text("记住了：\(w.joined(separator: "、"))").font(.system(size: 13)).foregroundStyle(Theme.sub) }
            HStack(spacing: 2) {
                Text("\(Self.fmtTime(item.date))\(item.mode == .dictate ? "" : " · \(item.mode.title)")").font(.system(size: 13)).foregroundStyle(Theme.faint)
                Spacer()
                rowIcon("doc.on.doc", "复制") { UIPasteboard.general.string = text; coordinator.showToast("已复制") }
                rowIcon("pencil", "改错字") { editingItem = item }
                rowIcon("trash", "删除") { withAnimation { store.history.removeAll { $0.id == item.id } } }
            }
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.top, 14).padding(.bottom, 4)
    }

    private func rowIcon(_ n: String, _ l: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: n).font(.system(size: 15)).foregroundStyle(Theme.sub).frame(width: 40, height: 40) }.buttonStyle(.plain).accessibilityLabel(l)
    }

    private static func dayTitle(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "今天" }
        if Calendar.current.isDateInYesterday(d) { return "昨天" }
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "M月d日 EEEE"
        return f.string(from: d)
    }

    private static func fmtTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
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
        VStack(alignment: .leading, spacing: 14) {
            Text("改成你想要的样子").font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.text).padding(.top, 10)
            Text("改过的人名、术语会记进词典，下次就不会错。").font(.system(size: 14)).foregroundStyle(Theme.sub)
            TextEditor(text: $draft).font(.system(size: 16)).scrollContentBackground(.hidden).padding(10)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous)).frame(minHeight: 110)
            if !item.raw.isEmpty && item.raw != item.text { Text("原话：\(item.raw)").font(.system(size: 13)).foregroundStyle(Theme.sub).lineLimit(3) }
            InkButton(title: "保存", enabled: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { onSave(draft); dismiss() }
        }
        .padding(20).background(Theme.page).presentationDragIndicator(.visible)
    }
}
