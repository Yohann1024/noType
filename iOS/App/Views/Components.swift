import SwiftUI

/// 首页、历史、词典、我的：左上大标题
struct PageTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack {
            Text(title).font(.system(size: 30, weight: .bold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
        .frame(height: 44).padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 10)
    }
}

/// 白底、极细描边的分组卡片
struct CardGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

struct CardLine: View { var body: some View { Rectangle().fill(Theme.line).frame(height: 1) } }

struct CardRow: View {
    var icon: String?
    let title: String
    var subtitle: String?
    var value: String?
    var trailing = "chevron.right"
    var body: some View {
        HStack(spacing: 12) {
            if let icon { Image(systemName: icon).font(.system(size: 17)).frame(width: 24).foregroundStyle(Theme.text) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                if let subtitle { Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.sub) }
            }
            Spacer(minLength: 12)
            if let value { Text(value).font(.system(size: 16)).foregroundStyle(Theme.sub).lineLimit(1) }
            Image(systemName: trailing).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
        }
        .padding(.horizontal, 16).frame(minHeight: 54).padding(.vertical, subtitle == nil ? 0 : 8)
        .contentShape(Rectangle())
    }
}

struct SectionHead: View {
    let icon: String, title: String
    var body: some View {
        Label(title, systemImage: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.sub)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4).padding(.top, 22).padding(.bottom, 8)
    }
}

struct FootNote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.sub).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 8)
    }
}

/// 二级页：居中标题 + 返回箭头
struct SubPage<Content: View>: View {
    let title: String
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView { VStack(spacing: 0) { content() }.padding(.horizontal, 18).padding(.bottom, 40) }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.page)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
    }
}

struct Chip: View {
    let title: String, active: Bool, action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Theme.onInk : Theme.text)
                .padding(.horizontal, 14).frame(height: 34)
                .background(active ? Theme.ink : Theme.fill, in: Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct InkButton: View {
    let title: String
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.onInk)
                .frame(maxWidth: .infinity).frame(height: 54).background(Theme.ink.opacity(enabled ? 1 : 0.35), in: Capsule())
        }
        .buttonStyle(.plain).disabled(!enabled)
    }
}

/// 底部弹出的单选列表
struct PickSheet: View {
    let title: String
    let options: [(id: String, name: String)]
    let selected: [String]
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                            .frame(width: 38, height: 38).background(Theme.fill, in: Circle())
                    }.buttonStyle(.plain).accessibilityLabel("关闭")
                    Spacer()
                }
            }
            .padding(16)
            ScrollView {
                CardGroup {
                    ForEach(Array(options.enumerated()), id: \.element.id) { i, o in
                        if i > 0 { CardLine() }
                        Button { onPick(o.id); dismiss() } label: {
                            HStack {
                                Text(o.name).font(.system(size: 16)).foregroundStyle(Theme.text)
                                Spacer()
                                if selected.contains(o.id) { Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.text) }
                            }
                            .padding(.horizontal, 16).frame(height: 54).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 18).padding(.bottom, 30)
            }
        }
        .background(Theme.page).presentationDragIndicator(.visible)
    }
}

/// 职业选择：常见职业 + 自己写（引导和「我的」共用）
struct OccupationEditor: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject private var vocab = OccupationVocabulary.shared
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TextField("比如：短视频运营、牙科医生", text: $draft)
                .font(.system(size: 17)).padding(.horizontal, 16).frame(height: 54)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .submitLabel(.done).onSubmit(save)
            FlowLayout(spacing: 8) {
                ForEach(OccupationVocabulary.suggestions, id: \.self) { job in
                    Chip(title: job, active: draft == job) { draft = draft == job ? "" : job; save() }
                }
            }
            status
        }
        .onAppear { draft = store.settings.occupation }
        .onDisappear(perform: save)
    }

    @ViewBuilder private var status: some View {
        let s = store.settings
        if vocab.isGenerating {
            HStack(spacing: 8) { ProgressView(); Text("正在准备行业词…") }.font(.system(size: 14)).foregroundStyle(Theme.sub)
        } else if vocab.failed && vocab.needsUpdate {
            Button("行业词没生成成功，点这里重试") { Task { await vocab.refreshIfNeeded() } }.font(.system(size: 14)).foregroundStyle(Theme.link)
        } else if !s.occupation.isEmpty && !s.occupationTerms.isEmpty && !vocab.needsUpdate {
            VStack(alignment: .leading, spacing: 10) {
                Text("已准备 \(s.occupationTerms.count) 个行业词，点一下可以去掉").font(.system(size: 14)).foregroundStyle(Theme.sub)
                FlowLayout(spacing: 6) {
                    ForEach(s.occupationTerms, id: \.self) { t in
                        Button { store.settings.occupationTerms.removeAll { $0 == t } } label: {
                            Text(t).font(.system(size: 13)).foregroundStyle(Theme.text).padding(.horizontal, 10).frame(height: 28).background(Theme.fill, in: Capsule())
                        }.buttonStyle(.plain).accessibilityLabel("去掉 \(t)")
                    }
                }
            }
        } else if !s.occupation.isEmpty && s.deepseekKey.isEmpty {
            Text("填好 AI 服务的 key 后，会自动准备这一行的专业词。").font(.system(size: 14)).foregroundStyle(Theme.sub)
        }
    }

    private func save() {
        let job = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if job != store.settings.occupation { store.settings.occupation = job }
        Task { await vocab.refreshIfNeeded() }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 320
        return CGSize(width: w, height: place(subviews, w).height)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, b.width).points) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
    private func place(_ s: Subviews, _ w: CGFloat) -> (points: [CGPoint], height: CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, pts: [CGPoint] = []
        for v in s {
            let z = v.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { x = 0; y += row + spacing; row = 0 }
            pts.append(CGPoint(x: x, y: y)); x += z.width + spacing; row = max(row, z.height)
        }
        return (pts, y + row)
    }
}
