import SwiftUI

struct DictionaryTab: View {
    enum Filter: String, CaseIterable { case all = "全部", auto = "自动学到", manual = "手动添加", snippets = "快捷短语" }
    @EnvironmentObject var store: AppStore
    @State private var filter: Filter = .all
    @State private var adding = false

    private var words: [DictWord] {
        switch filter {
        case .auto: return store.dictionary.filter(\.autoLearned)
        case .manual: return store.dictionary.filter { !$0.autoLearned }
        default: return store.dictionary
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PageTitle(title: "词典") {
                    Button { adding = true } label: {
                        Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.text).frame(width: 40, height: 40).background(Theme.fill, in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel("添加")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(Filter.allCases, id: \.self) { f in Chip(title: f.rawValue, active: filter == f) { filter = f } } }.padding(.horizontal, 18)
                }.padding(.bottom, 10)
                List {
                    if filter == .snippets {
                        ForEach(store.snippets) { s in row(s.trigger, s.expansion, auto: false) }.onDelete { store.snippets.remove(atOffsets: $0) }
                    } else {
                        ForEach(words) { w in row(w.word, w.note.isEmpty ? nil : "常被听成：\(w.note)", auto: w.autoLearned) }
                            .onDelete { o in let ids = o.map { words[$0].id }; store.dictionary.removeAll { ids.contains($0.id) } }
                    }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .overlay {
                    if filter == .snippets ? store.snippets.isEmpty : words.isEmpty {
                        VStack(spacing: 8) {
                            Text(filter == .snippets ? "还没有快捷短语" : "还没有词").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                            Text(filter == .snippets ? "设好「我的邮箱」，以后说这四个字就直接出完整邮箱。" : "总被听错的人名、品牌、术语加进来，就不会再写错。")
                                .font(.system(size: 14)).foregroundStyle(Theme.sub).multilineTextAlignment(.center)
                        }.padding(40)
                    }
                }
            }
            .background(Theme.page).toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $adding) { AddWordSheet(snippet: filter == .snippets).presentationDetents([.height(380)]) }
        }
    }

    private func row(_ title: String, _ sub: String?, auto: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                if let sub { Text(sub).font(.system(size: 13)).foregroundStyle(Theme.sub).lineLimit(2) }
            }
            Spacer()
            if auto { Image(systemName: "sparkles").font(.system(size: 14)).foregroundStyle(Theme.sub).accessibilityLabel("自动学到") }
        }
        .padding(.vertical, 6).listRowBackground(Color.clear).listRowSeparatorTint(Theme.line)
        .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18))
    }
}

private struct AddWordSheet: View {
    let snippet: Bool
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var a = ""
    @State private var b = ""
    private var ok: Bool { !a.trimmingCharacters(in: .whitespaces).isEmpty && (!snippet || !b.trimmingCharacters(in: .whitespaces).isEmpty) }

    var body: some View {
        VStack(spacing: 14) {
            Text(snippet ? "添加快捷短语" : "添加新词").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 8)
            field(snippet ? "你会怎么说，比如：我的邮箱" : "正确写法", $a)
            field(snippet ? "展开成什么" : "常被听成什么（可不填）", $b)
            InkButton(title: "添加", enabled: ok) {
                if snippet { store.upsertSnippet(trigger: a, expansion: b) } else { store.upsertDictionaryWord(a, note: b, autoLearned: false) }
                dismiss()
            }.padding(.top, 6)
            if !snippet {
                Button("从剪贴板一次导入多个词") {
                    let n = importPasted(UIPasteboard.general.string ?? "")
                    DictationCoordinator.shared.showToast(n > 0 ? "加了 \(n) 个词" : "剪贴板里没有新词。每行放一个词再试")
                    if n > 0 { dismiss() }
                }.font(.system(size: 15)).foregroundStyle(Theme.link).frame(height: 40)
            }
        }
        .padding(20).frame(maxHeight: .infinity, alignment: .top).background(Theme.page).presentationDragIndicator(.visible)
    }

    private func importPasted(_ text: String) -> Int {
        var have = Set(store.dictionary.map { $0.word.lowercased() })
        let new = text.components(separatedBy: CharacterSet(charactersIn: "\n\r,，、;；\t"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= 20 && have.insert($0.lowercased()).inserted }
        store.dictionary.insert(contentsOf: new.prefix(2000).map { DictWord(word: $0) }, at: 0)
        return min(new.count, 2000)
    }

    private func field(_ p: String, _ t: Binding<String>) -> some View {
        TextField(p, text: t).font(.system(size: 16)).padding(.horizontal, 16).frame(height: 52)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
