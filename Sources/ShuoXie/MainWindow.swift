import SwiftUI
import Combine
import AVFoundation
import UniformTypeIdentifiers

private enum Pane: String, CaseIterable, Identifiable {
    case home = "首页"
    case history = "历史"
    case dictionary = "词典"
    case memory = "记忆"
    case settings = "设置"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: return "house"
        case .history: return "clock"
        case .dictionary: return "character.book.closed"
        case .memory: return "sparkles"
        case .settings: return "gearshape"
        }
    }

    static var primaryTabs: [Pane] { [.home, .history, .dictionary, .memory] }
}

// MARK: - 极简视觉组件（Typeless 风格）

struct BrandLogoView: View {
    var size: CGFloat = 24
    private static let cachedImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "logo", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        let devPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Projects/shuoxie/Resources/logo.png")
        return NSImage(contentsOf: devPath)
    }()

    var body: some View {
        if let img = Self.cachedImage {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color(red: 0.08, green: 0.085, blue: 0.095))
                Image(systemName: "waveform")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }
    }
}

struct SoftCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
    }
}

private struct KeyBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }
}

// MARK: - 主窗口（1:1 极简侧栏 + 内容画布）

struct MainView: View {
    @ObservedObject var st = AppState.shared
    @ObservedObject var localASR = LocalASR.shared
    let controller: Controller
    @State private var pane: Pane = .home

    var body: some View {
        Group {
            if st.settings.onboardingDone {
                HStack(spacing: 0) {
                    sidebar
                    Divider().opacity(0.6)
                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .windowBackgroundColor))
                }
            } else {
                OnboardingView()
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 820, minHeight: 540)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 留出红黄绿窗口按钮顶部空间
            Spacer().frame(height: 36)

            // 品牌区：Logo + noType + 本地状态小圆点
            HStack(spacing: 10) {
                BrandLogoView(size: 26)
                Text("noType")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                    .help(st.settings.asrBackend == .local ? localASR.state.displayText : "云端 Cohere API")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)

            // 主导航（4 项，克制清爽）
            ForEach(Pane.primaryTabs) { tab in
                sidebarButton(tab)
            }

            Spacer()

            Divider().opacity(0.5).padding(.horizontal, 12).padding(.vertical, 4)

            // 左下角固定「设置」（1:1 Typeless 布局）
            sidebarButton(.settings)
                .padding(.bottom, 12)
        }
        .frame(width: 196)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.55))
    }

    private var statusDotColor: Color {
        guard st.settings.asrBackend == .local else {
            return st.settings.cohereKey.isEmpty ? .orange : .green
        }
        switch localASR.state {
        case .ready: return .green
        case .loading, .installing: return .blue
        case .stopped: return .secondary.opacity(0.5)
        case .uninitialized, .error: return .orange
        }
    }

    private func sidebarButton(_ tab: Pane) -> some View {
        let active = pane == tab
        return Button {
            pane = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                    .frame(width: 18)
                Text(tab.rawValue)
                    .font(.system(size: 13.5, weight: active ? .medium : .regular))
                Spacer()
            }
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private var detailPane: some View {
        switch pane {
        case .home:
            HomeView(st: st, onOpenSettings: { pane = .settings }, onOpenMemory: { pane = .memory }, onOpenHistory: { pane = .history })
        case .history:
            HistoryView(st: st)
        case .dictionary:
            DictionaryView(st: st)
        case .memory:
            MemoryAndStyleView(st: st)
        case .settings:
            SettingsView(st: st, hotkeys: controller.hotkeys)
        }
    }
}

// MARK: - 首页（极简仪表盘）

private struct HomeView: View {
    @ObservedObject var st: AppState
    @ObservedObject var localASR = LocalASR.shared
    @ObservedObject var memory = MemoryAssistant.shared
    var onOpenSettings: () -> Void
    var onOpenMemory: () -> Void
    var onOpenHistory: () -> Void

    @State private var axOK = Permissions.accessibility
    @State private var micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var fnOK = !Permissions.isSystemFnConflict
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private var totalChars: Int {
        st.history.reduce(0) { $0 + ($1.correctedText ?? $1.text).count }
    }

    private var savedMinutes: Int {
        // 语音比手打平均快 ~3 倍，按手打 45 字/分钟估算节省时间
        max(0, Int(round(Double(totalChars) / 45.0 * 0.72)))
    }

    private var needsAttention: Bool {
        !micOK || !axOK || (st.settings.scDictate.mods & Shortcut.fn != 0 && !fnOK)
            || (st.settings.asrBackend == .local && !localASR.state.isReady)
            || (st.settings.asrBackend == .cloud && st.settings.cohereKey.isEmpty)
            || st.settings.deepseekKey.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // 顶部标题 + 听写模式快速切换
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("按住说，松开就是字")
                            .font(.system(size: 24, weight: .semibold))
                        Text(subtitleText)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $st.settings.dictationOutputMode) {
                        Text("整段整理").tag(DictationOutputMode.afterFinish)
                        Text("边说边出字").tag(DictationOutputMode.liveStreaming)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }

                // 仅在有未就绪项时显示紧凑提示条；全部就绪后界面彻底清爽
                if needsAttention {
                    attentionCard
                }

                // 3 项极简核心指标
                HStack(spacing: 12) {
                    metricCard(value: "\(totalChars)", label: "累计输出字数")
                    metricCard(value: "\(st.history.count)", label: "语音输入次数")
                    metricCard(value: "\(savedMinutes) 分钟", label: "估算节省时间")
                }

                growthCard

                // 极简快捷键条
                SoftCard(padding: 14) {
                    HStack(spacing: 20) {
                        shortcutChip(st.settings.scDictate.display, "听写")
                        shortcutChip(st.settings.scAsk.display, "随便问")
                        shortcutChip(st.settings.scTranslate.display, "翻译")
                        shortcutChip(st.settings.scPasteLast.display, "重贴上次")
                        Spacer()
                        Text("Esc 取消").font(.caption).foregroundStyle(.tertiary)
                    }
                }

                // 日历与提醒动态（核心新能力入口）
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("日程与记忆").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Button("查看全部") { onOpenMemory() }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if st.memoryActions.isEmpty {
                        SoftCard(padding: 14) {
                            HStack(spacing: 12) {
                                Image(systemName: "calendar.badge.clock")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("随口提到行程或取消安排，自动同步到日历与提醒事项")
                                        .font(.system(size: 13, weight: .medium))
                                    Text("例如说「明天下午三点去公园玩」自动建日程；说「明天去公园不去了」自动取消。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !memory.calendarAuthorized || !memory.reminderAuthorized {
                                    Button("开启权限") {
                                        Task { await memory.requestAllAccess() }
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    } else {
                        SoftCard(padding: 8) {
                            VStack(spacing: 0) {
                                ForEach(Array(st.memoryActions.prefix(3).enumerated()), id: \.element.id) { idx, act in
                                    HStack(spacing: 10) {
                                        Image(systemName: act.kind.icon)
                                            .font(.system(size: 13))
                                            .foregroundStyle(act.kind == .cancelledEvent ? .orange : Color.accentColor)
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(act.title)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .strikethrough(act.undone)
                                                Text(act.undone ? "已撤销" : act.kind.label)
                                                    .font(.caption2)
                                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                                                    .foregroundStyle(.secondary)
                                            }
                                            if !act.detail.isEmpty {
                                                Text(act.detail).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        if !act.undone && act.kind != .updatedEvent {
                                            Button(act.kind == .cancelledEvent ? "恢复" : "撤销") {
                                                memory.undo(act)
                                            }
                                            .controlSize(.small)
                                            .buttonStyle(.bordered)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 8)
                                    if idx < min(2, st.memoryActions.count - 1) {
                                        Divider().opacity(0.5)
                                    }
                                }
                            }
                        }
                    }
                }

                // 最近 3 条语音记录
                if !st.history.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近记录").font(.system(size: 14, weight: .semibold))
                            Spacer()
                            Button("全部历史") { onOpenHistory() }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        SoftCard(padding: 8) {
                            VStack(spacing: 0) {
                                let recent = Array(st.history.prefix(3))
                                ForEach(Array(recent.enumerated()), id: \.element.id) { idx, item in
                                    HStack(alignment: .top, spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text((item.correctedText ?? item.text).isEmpty ? "（未识别到文字）" : (item.correctedText ?? item.text))
                                                .font(.system(size: 13))
                                                .lineLimit(2)
                                            HStack(spacing: 6) {
                                                Text(item.date.formatted(date: .omitted, time: .shortened))
                                                if !item.app.isEmpty { Text("· \(item.app)") }
                                            }
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                        }
                                        Spacer()
                                        Button {
                                            TextIO.copy(item.correctedText ?? item.text)
                                        } label: {
                                            Image(systemName: "doc.on.doc")
                                                .font(.system(size: 12))
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("复制")
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 8)
                                    if idx < recent.count - 1 {
                                        Divider().opacity(0.5)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 38)
            .padding(.bottom, 28)
        }
        .onReceive(timer) { _ in
            axOK = Permissions.accessibility
            micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            fnOK = !Permissions.isSystemFnConflict
            memory.refreshPermissions()
        }
    }

    /// 越用越懂你：学会了多少词、多少习惯，最近学了什么
    private var growthCard: some View {
        let learned = st.dictionary.filter(\.autoLearned).sorted { $0.createdAt > $1.createdAt }
        let habits = st.styleProfile.globalRules.count + st.styleProfile.appStyles.reduce(0) { $0 + $1.learnedRules.count }
        return SoftCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text("越用越懂你").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text([
                        "学会 \(learned.count) 个词",
                        st.settings.occupationTerms.isEmpty ? "" : "\(st.settings.occupation)用词 \(st.settings.occupationTerms.count) 个",
                        habits == 0 ? "" : "摸清 \(habits) 个习惯",
                    ].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if learned.isEmpty {
                    Text("出字后直接在原处改掉错字，下次它就会写对。").font(.system(size: 12.5)).foregroundStyle(.secondary)
                } else {
                    WrapLayout(spacing: 6) {
                        ForEach(learned.prefix(8)) { w in
                            HStack(spacing: 5) {
                                if !w.note.isEmpty { Text(w.note).strikethrough().foregroundStyle(.tertiary) }
                                Text(w.word).fontWeight(.medium)
                            }
                            .font(.system(size: 12.5)).padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(Color.primary.opacity(0.06)))
                        }
                    }
                }
            }
        }
    }

    private var subtitleText: String {
        if st.settings.asrBackend == .local {
            switch localASR.state {
            case .ready(let m):
                let more = localASR.download.map { $0.error == nil ? " · 新模型下载中 \($0.percent)%" : "" } ?? ""
                return "\(LocalASR.shortName(for: m)) 就绪 · \(st.settings.deepseekModel)\(more)"
            case .loading(let m), .installing(let m):
                return m
            default:
                return "本地 MLX 离线转写 · 越用越懂你的词典与记忆"
            }
        }
        return "云端 Cohere API · \(st.settings.deepseekModel)"
    }

    private var attentionCard: some View {
        SoftCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                if !micOK {
                    alertRow("需要麦克风权限", actionTitle: "去开启") {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                        Permissions.openSettings("Privacy_Microphone")
                    }
                }
                if !axOK {
                    alertRow("需要辅助功能权限（监听快捷键与自动上屏）", actionTitle: "去开启") {
                        Permissions.promptAccessibility()
                        Permissions.openSettings("Privacy_Accessibility")
                    }
                }
                if st.settings.scDictate.mods & Shortcut.fn != 0 && !fnOK {
                    alertRow("系统 Fn 键默认会弹表情框，建议关闭", actionTitle: "一键关闭") {
                        Permissions.disableSystemFnAction()
                        fnOK = !Permissions.isSystemFnConflict
                    }
                }
                if st.settings.asrBackend == .local && !localASR.state.isReady {
                    HStack {
                        if case .loading = localASR.state { ProgressView().controlSize(.small) }
                        else if case .installing = localASR.state { ProgressView().controlSize(.small) }
                        else { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange) }
                        Text("本地引擎：\(localASR.state.displayText)").font(.system(size: 12.5))
                        Spacer()
                        if case .loading = localASR.state {} else if case .installing = localASR.state {} else {
                            Button("加载模型") {
                                Task { try? await localASR.loadModel(modelID: st.settings.localASRModel, hfMirror: st.settings.hfMirror) }
                            }
                            .controlSize(.small)
                        }
                    }
                }
                if st.settings.asrBackend == .cloud && st.settings.cohereKey.isEmpty {
                    alertRow("尚未填写 Cohere API key", actionTitle: "去设置", action: onOpenSettings)
                }
                if st.settings.deepseekKey.isEmpty {
                    alertRow("尚未填写 DeepSeek API key（用于整理、排版、日程识别）", actionTitle: "去设置", action: onOpenSettings)
                }
            }
        }
    }

    private func alertRow(_ text: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            Text(text).font(.system(size: 12.5))
            Spacer()
            Button(actionTitle, action: action).controlSize(.small)
        }
    }

    private func metricCard(value: String, label: String) -> some View {
        SoftCard(padding: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func shortcutChip(_ key: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            KeyBadge(text: key)
            Text(title).font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 历史（1:1 Typeless 搜索 + 卡片流 + 悬停操作）

private struct HistoryView: View {
    @ObservedObject var st: AppState
    @State private var query = ""
    @State private var filter: Mode? = nil
    @State private var retrying: UUID?
    @State private var editingId: UUID?
    @State private var editDraft = ""
    @State private var hoveredId: UUID?
    @State private var confirmClear = false

    private var filtered: [HistoryItem] {
        st.history.filter { item in
            if let f = filter, item.mode != f { return false }
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return item.text.localizedCaseInsensitiveContains(q)
                || item.raw.localizedCaseInsensitiveContains(q)
                || (item.correctedText?.localizedCaseInsensitiveContains(q) == true)
                || item.app.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部极简栏
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("历史").font(.system(size: 22, weight: .semibold))
                    Spacer()
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.tertiary).font(.system(size: 12))
                        TextField("搜索记录…", text: $query)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(width: 210)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))

                    Menu {
                        Button("清空全部历史与录音", role: .destructive) { confirmClear = true }
                            .disabled(st.history.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                HStack(spacing: 6) {
                    filterPill("全部", active: filter == nil) { filter = nil }
                    ForEach(Mode.allCases, id: \.self) { m in
                        filterPill(m.title, active: filter == m) { filter = m }
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 12)

            Divider().opacity(0.5)

            if filtered.isEmpty {
                Spacer()
                Text(st.history.isEmpty ? "还没有语音记录" : "没有匹配的记录")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(filtered) { item in
                            historyRow(item)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
                }
            }
        }
        .confirmationDialog("删除全部历史和录音？删了找不回来。", isPresented: $confirmClear) {
            Button("全部删除", role: .destructive) { st.deleteAllHistory() }
        }
    }

    private func filterPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12.5, weight: active ? .medium : .regular))
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(active ? Color.primary.opacity(0.09) : Color.clear))
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        let isHovered = hoveredId == item.id
        return SoftCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(item.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    if !item.app.isEmpty {
                        Text(item.app)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if item.mode != .dictate {
                        Text(item.mode.title)
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .foregroundStyle(.secondary)
                    }
                    if let learned = item.learnedWords, !learned.isEmpty {
                        Text("+词典：\(learned.joined(separator: "、"))")
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                    if retrying == item.id {
                        ProgressView().controlSize(.small)
                    } else if isHovered || editingId == item.id {
                        HStack(spacing: 10) {
                            Button { TextIO.copy(item.correctedText ?? item.text) } label: { Image(systemName: "doc.on.doc") }
                                .help("复制").disabled(item.text.isEmpty)
                            Button { startEdit(item) } label: { Image(systemName: "pencil") }
                                .help("纠正并学习").disabled(item.text.isEmpty)
                            Button { retry(item) } label: { Image(systemName: "arrow.clockwise") }
                                .help("用原录音重试").disabled(item.audioFile == nil || retrying != nil)
                            Menu {
                                if item.audioFile != nil {
                                    Button("在访达中显示录音") { reveal(item) }
                                }
                                Button("删除", role: .destructive) { st.deleteHistory(item) }
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                    }
                }

                if editingId == item.id {
                    VStack(alignment: .leading, spacing: 8) {
                        TextEditor(text: $editDraft)
                            .font(.system(size: 13.5))
                            .frame(minHeight: 56, maxHeight: 130)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.5)))
                        HStack {
                            Text("保存后将自动学进词典与文风").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("取消") { editingId = nil }.controlSize(.small)
                            Button("保存并学习") { saveEdit(item) }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(editDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } else {
                    let shown = item.correctedText ?? item.text
                    Text(shown.isEmpty ? "（处理失败，悬停可点重试）" : shown)
                        .font(.system(size: 13.5))
                        .textSelection(.enabled)
                        .foregroundStyle(shown.isEmpty ? .secondary : .primary)
                }
            }
        }
        .onHover { hovering in
            hoveredId = hovering ? item.id : (hoveredId == item.id ? nil : hoveredId)
        }
    }

    private func startEdit(_ item: HistoryItem) {
        editingId = item.id
        editDraft = item.correctedText ?? item.text
    }

    private func saveEdit(_ item: HistoryItem) {
        let edited = editDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        editingId = nil
        guard !edited.isEmpty else { return }
        let baseBefore = item.correctedText ?? item.text
        Task { @MainActor in
            await LearningEngine.shared.processCorrection(
                historyId: item.id, app: item.app, raw: item.raw, before: baseBefore, after: edited, fromMonitor: false
            )
        }
    }

    private func reveal(_ item: HistoryItem) {
        guard let f = item.audioFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([st.recordingsDir.appendingPathComponent(f)])
    }

    private func retry(_ item: HistoryItem) {
        guard let f = item.audioFile else { return }
        let fileURL = st.recordingsDir.appendingPathComponent(f)
        guard let wav = try? Data(contentsOf: fileURL) else { return }
        retrying = item.id
        Task { @MainActor in
            defer { retrying = nil }
            guard let raw = try? await ASR.transcribe(wav: wav, fileURL: fileURL, settings: st.settings), !raw.isEmpty,
                  let out = try? await Controller.produce(
                    raw: raw, mode: item.mode, app: item.app, selection: "",
                    settings: st.settings, words: st.dictionary, snippets: st.snippets, facts: st.personalFacts, style: st.styleProfile
                  ),
                  let i = st.history.firstIndex(where: { $0.id == item.id }) else { return }
            st.history[i].raw = raw
            st.history[i].text = out.text
        }
    }
}

// MARK: - 词典（1:1 Typeless 极简词条列表）

private struct DictionaryView: View {
    enum Tab: String, CaseIterable { case words = "专有名词", snippets = "快捷短语" }
    enum Filter: String, CaseIterable { case all = "全部", auto = "自动学到", manual = "手动" }
    @ObservedObject var st: AppState
    @State private var tab: Tab = .words
    @State private var showAddBar = false
    @State private var word = ""
    @State private var note = ""
    @State private var trigger = ""
    @State private var expansion = ""
    @State private var filter: Filter = .all

    private var list: [DictWord] {
        st.dictionary.filter {
            switch filter {
            case .all: return true
            case .auto: return $0.autoLearned
            case .manual: return !$0.autoLearned
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("词典").font(.system(size: 22, weight: .semibold))
                    Picker("", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                    .padding(.leading, 8)
                    Spacer()
                    if tab == .words {
                        Button("导入 CSV", action: importCSV)
                        Button("复制全部") { TextIO.copy(st.dictionary.map(\.word).joined(separator: "\n")) }.help("复制后可以在 iPhone 版的词典里一次粘贴进去")
                            .controlSize(.regular)
                    }
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { showAddBar.toggle() }
                    } label: {
                        Label(tab == .words ? "新词" : "新短语", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }

                if tab == .words {
                    HStack(spacing: 6) {
                        ForEach(Filter.allCases, id: \.self) { f in
                            Button(f.rawValue) { filter = f }
                                .buttonStyle(.plain)
                                .font(.system(size: 12.5, weight: filter == f ? .medium : .regular))
                                .foregroundStyle(filter == f ? Color.primary : Color.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Capsule().fill(filter == f ? Color.primary.opacity(0.09) : Color.clear))
                        }
                        Spacer()
                        Text("粘贴后手动修改错字也会自动学进这里").font(.caption).foregroundStyle(.tertiary)
                    }
                } else {
                    Text("说一句触发词（如「我的邮箱」「会议链接」），0ms 自动展开成长文本，像 Wispr Flow Snippets 一样省事。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if showAddBar {
                    SoftCard(padding: 12) {
                        if tab == .words {
                            HStack(spacing: 8) {
                                TextField("正确写法（人名、品牌、术语）", text: $word).onSubmit(add)
                                TextField("常被听错成什么（可选）", text: $note).onSubmit(add).frame(width: 180)
                                Button("添加", action: add)
                                    .buttonStyle(.borderedProminent)
                                    .disabled(word.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        } else {
                            VStack(spacing: 8) {
                                HStack(spacing: 8) {
                                    TextField("触发词（如：我的邮箱）", text: $trigger).frame(width: 180)
                                    TextField("展开内容（邮箱、地址、常用回复模板…）", text: $expansion).onSubmit(addSnippet)
                                    Button("添加", action: addSnippet)
                                        .buttonStyle(.borderedProminent)
                                        .disabled(trigger.trimmingCharacters(in: .whitespaces).isEmpty || expansion.trimmingCharacters(in: .whitespaces).isEmpty)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 12)

            Divider().opacity(0.5)

            if tab == .words {
                if list.isEmpty {
                    Spacer()
                    Text(st.dictionary.isEmpty ? "把常被听错的词加进来，或直接在输入框改错字让 noType 自动记住。" : "当前筛选下没有词条")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(list) { w in
                                SoftCard(padding: 12) {
                                    HStack {
                                        Text(w.word).font(.system(size: 13.5, weight: .medium))
                                        if !w.note.isEmpty {
                                            Text("← \(w.note)").font(.system(size: 12.5)).foregroundStyle(.secondary)
                                        }
                                        if w.autoLearned {
                                            Text("自动")
                                                .font(.caption2)
                                                .padding(.horizontal, 6).padding(.vertical, 1)
                                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                                .foregroundStyle(Color.accentColor)
                                        }
                                        Spacer()
                                        Button {
                                            st.dictionary.removeAll { $0.id == w.id }
                                        } label: {
                                            Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 16)
                    }
                }
            } else {
                if st.snippets.isEmpty {
                    Spacer()
                    VStack(spacing: 6) {
                        Text("还没有快捷短语").font(.system(size: 14, weight: .medium))
                        Text("例如设置「我的邮箱 → name@company.com」，以后说「我的邮箱」直接秒出完整邮箱。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(st.snippets) { s in
                                SoftCard(padding: 12) {
                                    HStack(alignment: .top, spacing: 10) {
                                        Text(s.trigger)
                                            .font(.system(size: 13, weight: .semibold))
                                            .padding(.horizontal, 8).padding(.vertical, 3)
                                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
                                        Text(s.expansion)
                                            .font(.system(size: 13))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                        Spacer()
                                        Button {
                                            st.snippets.removeAll { $0.id == s.id }
                                        } label: {
                                            Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.vertical, 16)
                    }
                }
            }
        }
    }

    private func add() {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return }
        st.upsertDictionaryWord(w, note: note.trimmingCharacters(in: .whitespaces), autoLearned: false)
        word = ""; note = ""
        showAddBar = false
    }

    private func addSnippet() {
        guard st.upsertSnippet(trigger: trigger, expansion: expansion) else { return }
        trigger = ""; expansion = ""
        showAddBar = false
    }

    private func importCSV() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard p.runModal() == .OK, let url = p.url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(whereSeparator: \.isNewline) {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let w = cols.first, !w.isEmpty else { continue }
            st.upsertDictionaryWord(w, note: cols.count > 1 ? cols[1] : "", autoLearned: false)
        }
    }
}

// MARK: - 记忆（日程提醒同步 + 长期记忆 + 个性化文风）

private struct MemoryAndStyleView: View {
    enum SubTab: String, CaseIterable { case schedule = "日程与记忆", style = "我的文风" }
    @ObservedObject var st: AppState
    @ObservedObject var memory = MemoryAssistant.shared
    @ObservedObject var learning = LearningEngine.shared
    @State private var subTab: SubTab = .schedule
    @State private var newFact = ""
    @State private var newAppName = ""
    @State private var confirmResetStyle = false

    private let commonApps = ["微信", "Slack", "飞书", "钉钉", "Mail", "备忘录", "Notion", "Cursor", "Antigravity"]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("记忆").font(.system(size: 22, weight: .semibold))
                Spacer()
                Picker("", selection: $subTab) {
                    ForEach(SubTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
            }
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 14)

            Divider().opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if subTab == .schedule {
                        scheduleAndFactsContent
                    } else {
                        styleContent
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
            }
        }
        .onAppear { memory.refreshPermissions() }
        .confirmationDialog("清空所有自动学到的文风规则和样本？", isPresented: $confirmResetStyle) {
            Button("清空已学内容", role: .destructive) {
                st.styleProfile.globalRules = []
                st.styleProfile.samples = []
                st.styleProfile.samplesSinceLastAnalysis = 0
                st.styleProfile.lastAnalyzedAt = nil
                for i in st.styleProfile.appStyles.indices {
                    st.styleProfile.appStyles[i].learnedRules = []
                    st.styleProfile.appStyles[i].sampleCount = 0
                }
            }
        }
    }

    @ViewBuilder
    private var scheduleAndFactsContent: some View {
        SoftCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("自动识别口述中的行程、提醒与取消安排", isOn: $st.settings.autoMemorySchedule)
                    .font(.system(size: 13.5, weight: .medium))
                HStack(spacing: 12) {
                    permBadge(ok: memory.calendarAuthorized, title: "系统日历") {
                        Task { _ = await memory.requestCalendarAccess() }
                    }
                    permBadge(ok: memory.reminderAuthorized, title: "提醒事项") {
                        Task { _ = await memory.requestReminderAccess() }
                    }
                    Spacer()
                    Text("后台静默分析，不影响听写速度").font(.caption).foregroundStyle(.tertiary)
                }
            }
        }

        // 日历与提醒动态列表
        VStack(alignment: .leading, spacing: 8) {
            Text("自动同步记录").font(.system(size: 14, weight: .semibold))
            if st.memoryActions.isEmpty {
                SoftCard(padding: 14) {
                    Text("还没有自动写入记录。试着口述「明天下午三点去公园玩」，或说「明天去公园不去了」，noType 会自动写入或取消系统日历。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(st.memoryActions) { act in
                    SoftCard(padding: 12) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: act.kind.icon)
                                .font(.system(size: 14))
                                .foregroundStyle(act.kind == .cancelledEvent ? .orange : Color.accentColor)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(act.title)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .strikethrough(act.undone)
                                    Text(act.undone ? "已撤销" : act.kind.label)
                                        .font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                                        .foregroundStyle(.secondary)
                                }
                                if !act.detail.isEmpty {
                                    Text(act.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                if !act.sourceQuote.isEmpty {
                                    Text("原话：\(act.sourceQuote)")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(2)
                                }
                            }
                            Spacer()
                            if !act.undone && act.kind != .updatedEvent {
                                Button(act.kind == .cancelledEvent ? "恢复" : "撤销") {
                                    memory.undo(act)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }

        // 长期个人记忆
        VStack(alignment: .leading, spacing: 8) {
            Text("它记住的关于你").font(.system(size: 14, weight: .semibold))
            SoftCard(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("也可以手动告诉它（如：每周五下午固定有产品周会）", text: $newFact)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(addFact)
                        Button("记住", action: addFact)
                            .disabled(newFact.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if st.personalFacts.isEmpty {
                        Text("用得越久，它会悄悄记住你的长期计划与习惯偏好。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(st.personalFacts) { f in
                            HStack {
                                Text(f.category)
                                    .font(.caption2)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                                    .foregroundStyle(.secondary)
                                Text(f.fact).font(.system(size: 13))
                                Spacer()
                                Button {
                                    st.personalFacts.removeAll { $0.id == f.id }
                                } label: {
                                    Image(systemName: "xmark").font(.caption2).foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var styleContent: some View {
        SoftCard(padding: 14) {
            HStack {
                Toggle("自动学习并贴合我的表达文风", isOn: $st.settings.autoLearnStyle)
                    .font(.system(size: 13.5, weight: .medium))
                Spacer()
                if learning.isAnalyzingStyle { ProgressView().controlSize(.small) }
                Button("立即提炼") {
                    Task { await learning.analyzeStyleNow(silent: false) }
                }
                .controlSize(.small)
                .disabled(learning.isAnalyzingStyle || st.settings.deepseekKey.isEmpty)
                Button("清空已学", role: .destructive) { confirmResetStyle = true }
                    .controlSize(.small)
            }
        }

        SoftCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("全局偏好").font(.system(size: 13.5, weight: .semibold))
                TextField("自定义全局风格（如：尽量简短直接、不要客套话）", text: $st.styleProfile.customGlobalRule)
                    .textFieldStyle(.roundedBorder)
                if !st.styleProfile.globalRules.isEmpty {
                    ForEach(Array(st.styleProfile.globalRules.enumerated()), id: \.offset) { idx, r in
                        HStack {
                            Image(systemName: "sparkles").font(.caption).foregroundStyle(Color.accentColor)
                            Text(r).font(.system(size: 13))
                            Spacer()
                            Button { st.styleProfile.globalRules.remove(at: idx) } label: {
                                Image(systemName: "xmark").font(.caption2).foregroundStyle(.tertiary)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }

        SoftCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("分应用语气").font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    Menu("+ 添加应用") {
                        ForEach(commonApps, id: \.self) { app in
                            Button(app) { st.ensureAppStyle(for: app) }
                        }
                    }
                    .controlSize(.small)
                }
                if st.styleProfile.appStyles.isEmpty {
                    Text("听写过的应用会自动出现在这里，可为每个应用单独设置语气。").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach($st.styleProfile.appStyles) { $rule in
                        HStack {
                            Text(rule.appName).font(.system(size: 13, weight: .medium)).frame(width: 110, alignment: .leading)
                            Picker("", selection: $rule.tone) {
                                ForEach(TonePreset.allCases) { Text($0.rawValue).tag($0) }
                            }.frame(width: 115)
                            TextField("专属要求（可选）", text: $rule.customRule)
                                .textFieldStyle(.roundedBorder)
                            Button {
                                let id = rule.id
                                st.styleProfile.appStyles.removeAll { $0.id == id }
                            } label: {
                                Image(systemName: "trash").font(.caption).foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func permBadge(ok: Bool, title: String, onGrant: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(ok ? .green : .orange)
            Text(title).font(.caption)
            if !ok {
                Button("授权", action: onGrant).controlSize(.mini)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
    }

    private func addFact() {
        let t = newFact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        st.personalFacts.insert(PersonalFact(fact: t, category: "手动"), at: 0)
        newFact = ""
    }
}

// MARK: - 设置（4 标签分页，告别超长滚屏墙）

private struct SettingsView: View {
    enum Tab: String, CaseIterable {
        case general = "通用"
        case shortcuts = "快捷键"
        case audio = "音频"
        case engine = "AI 引擎"
    }

    @ObservedObject var st: AppState
    @ObservedObject var localASR = LocalASR.shared
    let hotkeys: HotkeyManager

    @State private var tab: Tab = .general
    @State private var mics = AudioDevices.inputs()
    @State private var fnOK = !Permissions.isSystemFnConflict
    @State private var vpRecorder = Recorder()
    @State private var vpRecording = false
    @State private var vpCountdown = 5
    @State private var vpBusy = false
    @State private var vpMessage = ""

    private let languages = [("auto", "自动识别"), ("zh", "中文"), ("en", "英语"), ("ja", "日语"), ("ko", "韩语"), ("fr", "法语"),
                             ("de", "德语"), ("es", "西班牙语"), ("pt", "葡萄牙语"), ("it", "意大利语"), ("nl", "荷兰语"),
                             ("pl", "波兰语"), ("el", "希腊语"), ("vi", "越南语"), ("ar", "阿拉伯语")]
    private let targets = ["英语", "简体中文", "繁体中文", "日语", "韩语", "法语", "德语", "西班牙语", "葡萄牙语", "意大利语", "俄语", "阿拉伯语", "越南语", "泰语"]
    private let retentions: [(Double, String)] = [(-1, "永久"), (31_536_000, "1 年"), (2_592_000, "1 个月"), (604_800, "1 周"), (86_400, "24 小时"), (0, "不保存")]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("设置").font(.system(size: 22, weight: .semibold))
                Spacer()
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 300)
            }
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 14)

            Divider().opacity(0.5)

            Form {
                switch tab {
                case .general: generalTab
                case .shortcuts: shortcutsTab
                case .audio: audioTab
                case .engine: engineTab
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .onAppear {
            mics = AudioDevices.inputs()
            localASR.refreshEnvironmentState()
            st.refreshVoiceprintStatus()
            fnOK = !Permissions.isSystemFnConflict
        }
    }

    @ViewBuilder
    private var generalTab: some View {
        Section("听写与语言") {
            Picker("听写输出方式", selection: $st.settings.dictationOutputMode) {
                ForEach(DictationOutputMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("我说的语言", selection: $st.settings.language) {
                ForEach(languages, id: \.0) { Text($0.1).tag($0.0) }
            }
            Picker("翻译成", selection: $st.settings.translateTarget) {
                ForEach(targets, id: \.self) { Text($0).tag($0) }
            }
        }
        Section("你的职业（可不填，用来听准专业词）") {
            OccupationEditor()
            if HabitStore.shared.canImport { TypelessImportRow() }
        }
        Section("智能整理与记忆") {
            Toggle("自动整理文字（去口头语、落实改口、修正错词）", isOn: $st.settings.polish)
            Toggle("自动智能排版（多要点自动分点列表与分段）", isOn: $st.settings.autoFormat)
                .disabled(!st.settings.polish)
            Toggle("参考屏幕上的内容纠错（整窗文字只在本机比对；窗口标题和光标前后的文字会发给 DeepSeek）", isOn: $st.settings.useContextAwareness)
            Toggle("纠正后自动加入词典", isOn: $st.settings.autoLearnDict)
            Toggle("自动写入或取消系统日历与提醒事项", isOn: $st.settings.autoMemorySchedule)
        }
        Section("随便问") {
            Toggle("从屏幕顶上的刘海长出来", isOn: $st.settings.useIsland)
            Text("按 \(st.settings.scAsk.display) 说话。除了提问和代写，也能说「来点音乐」「放周杰伦的晴天」「声音小点」「打开计算器」。").font(.caption).foregroundStyle(.secondary)
        }
        Section("应用") {
            Button("重新看一遍引导") { st.settings.onboardingStep = 0; st.settings.onboardingDone = false }
            Toggle("开机自动启动", isOn: $st.settings.launchAtLogin)
            Toggle("在程序坞显示图标", isOn: $st.settings.showInDock)
            Picker("历史保留", selection: $st.settings.historyRetention) {
                ForEach(retentions, id: \.0) { Text($0.1).tag($0.0) }
            }
        }
    }

    @ViewBuilder
    private var shortcutsTab: some View {
        Section("全局快捷键") {
            ShortcutRow(title: "听写", sc: $st.settings.scDictate, hotkeys: hotkeys)
            ShortcutRow(title: "随便问", sc: $st.settings.scAsk, hotkeys: hotkeys)
            ShortcutRow(title: "翻译", sc: $st.settings.scTranslate, hotkeys: hotkeys)
            ShortcutRow(title: "粘贴上一条", sc: $st.settings.scPasteLast, hotkeys: hotkeys)
            Button("恢复默认快捷键") {
                let d = Settings()
                st.settings.scDictate = d.scDictate; st.settings.scAsk = d.scAsk
                st.settings.scTranslate = d.scTranslate; st.settings.scPasteLast = d.scPasteLast
            }
        }
        Section("系统 Fn / 🌐 键冲突") {
            LabeledContent("表情弹窗状态") {
                HStack(spacing: 8) {
                    Text(fnOK ? "已关闭（可用 ⌃⌘Space 开表情）" : "未关闭，按 Fn 可能弹表情框")
                        .foregroundStyle(fnOK ? Color.secondary : Color.orange)
                    if !fnOK {
                        Button("一键关闭") {
                            Permissions.disableSystemFnAction()
                            fnOK = !Permissions.isSystemFnConflict
                        }
                    }
                    Button("键盘设置") { Permissions.openKeyboardSettings() }
                }
            }
        }
    }

    @ViewBuilder
    private var audioTab: some View {
        Section("麦克风与音效") {
            Picker("麦克风", selection: $st.settings.micUID) {
                Text("自动（跟随系统）").tag("")
                ForEach(mics) { Text($0.name).tag($0.uid) }
            }
            Toggle("提示音", isOn: $st.settings.sounds)
            if st.settings.sounds {
                Picker("音效风格", selection: $st.settings.soundStyle) {
                    ForEach(SoundStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                HStack {
                    Button("试听开始音") { Sounds.start(force: true) }
                    Button("试听结束音") { Sounds.stop(force: true) }
                    Button("试听取消音") { Sounds.cancel(force: true) }
                }
            }
            Toggle("说话时静音电脑上的其他声音", isOn: $st.settings.muteBackground)
        }
        Section("防旁人串音（高级可选）") {
            LabeledContent("系统神经引擎降噪") {
                Button("开启 macOS「语音突显」") {
                    AVCaptureDevice.showSystemUserInterface(.microphoneModes)
                }
            }
            LabeledContent("专属声纹") {
                HStack(spacing: 8) {
                    if vpRecording {
                        ProgressView().controlSize(.small)
                        Text("请正常说话（\(vpCountdown)s）…").foregroundStyle(Color.accentColor)
                    } else if vpBusy {
                        ProgressView().controlSize(.small)
                        Text("正在提取…").foregroundStyle(.secondary)
                    } else {
                        Text(st.hasVoiceprint ? "已录入" : "未录入").foregroundStyle(.secondary)
                        Button(st.hasVoiceprint ? "重录 5 秒" : "录 5 秒") { startVoiceprintRecording() }
                        if st.history.contains(where: { $0.audioFile != nil && $0.duration >= 2.5 }) {
                            Button("从历史提取") { enrollFromHistory() }
                        }
                        if st.hasVoiceprint {
                            Button("删除", role: .destructive) { st.deleteVoiceprint(); vpMessage = "已删除声纹" }
                        }
                    }
                }
            }
            if !vpMessage.isEmpty {
                Text(vpMessage).font(.caption).foregroundStyle(.secondary)
            }
            Toggle("声纹过滤（嘈杂/多人同话题时可开；平时建议关，用 0ms AI 语义过滤）", isOn: $st.settings.voiceprintEnabled)
                .disabled(!st.hasVoiceprint || st.settings.asrBackend != .local)
            if st.settings.voiceprintEnabled && st.hasVoiceprint {
                Picker("过滤严格度", selection: $st.settings.voiceprintThreshold) {
                    Text("宽松（0.38）").tag(0.38)
                    Text("标准（0.45）").tag(0.45)
                    Text("严格（0.55）").tag(0.55)
                }
            }
            Toggle("硬件回声消除 AUVP（仅限内置麦；无线/外接麦请关闭）", isOn: $st.settings.voiceIsolation)
        }
    }

    @ViewBuilder
    private var engineTab: some View {
        Section("语音转写（ASR）") {
            Picker("运行方式", selection: $st.settings.asrBackend) {
                ForEach(ASRBackend.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)

            if st.settings.asrBackend == .local {
                Picker("本地模型", selection: $st.settings.localASRModel) {
                    ForEach(LocalASR.modelOptions, id: \.id) { opt in
                        let cached = localASR.isModelCached(opt.id) ? " · 已下载" : ""
                        Text("\(opt.title)（\(opt.size)\(cached)）").tag(opt.id)
                    }
                }
                Picker("转写模式", selection: $st.settings.localTranscriptMode) {
                    Text("精简（推荐）").tag("clean")
                    Text("逐字").tag("verbatim")
                }
                LabeledContent("运行状态") {
                    HStack(spacing: 8) {
                        if isLocalBusy { ProgressView().controlSize(.small) }
                        Text(localASR.state.displayText).foregroundStyle(.secondary)
                    }
                }
                if let d = localASR.download {
                    LabeledContent(d.error == nil ? "正在后台下载" : "下载没完成") {
                        HStack(spacing: 8) {
                            if d.error == nil {
                                ProgressView(value: Double(d.percent), total: 100).frame(width: 120)
                                Text("\(d.percent)%，下完自动换上").foregroundStyle(.secondary)
                            } else {
                                Text("先继续用原来的模型").foregroundStyle(.secondary).help(d.error ?? "")
                                Button("重试") { localASR.retryDownload() }
                            }
                        }
                    }
                }
                HStack {
                    Button("加载 / 预热模型") {
                        Task { try? await localASR.loadModel(modelID: st.settings.localASRModel, hfMirror: st.settings.hfMirror) }
                    }.disabled(isLocalBusy)
                    Button("卸载释放内存") {
                        Task { await localASR.unloadModel() }
                    }.disabled(!localASR.state.isReady)
                }
                TextField("HuggingFace 镜像（可选）", text: $st.settings.hfMirror)
            } else {
                SecureField("Cohere API key", text: $st.settings.cohereKey)
                Picker("云端模型", selection: $st.settings.cohereModel) {
                    Text("Transcribe 2").tag("cohere-transcribe-2.0")
                    Text("Transcribe 2 Nano").tag("cohere-transcribe-2.0-nano")
                }
            }
        }
        Section("大语言模型（整理 / 排版 / 问答 / 日程）") {
            SecureField("DeepSeek API key", text: $st.settings.deepseekKey)
            Picker("快捷模型", selection: $st.settings.deepseekModel) {
                Text("DeepSeek V4.1 Flash（deepseek-flash · 推荐）").tag("deepseek-flash")
                Text("DeepSeek V4 Pro（deepseek-v4-pro）").tag("deepseek-v4-pro")
                Text("DeepSeek Chat（deepseek-chat）").tag("deepseek-chat")
            }
            TextField("模型 ID", text: $st.settings.deepseekModel)
            TextField("接口地址", text: $st.settings.deepseekBase)
        }
    }

    private func startVoiceprintRecording() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            vpMessage = "请先开启麦克风权限"
            return
        }
        vpMessage = ""
        vpRecorder.start(micUID: st.settings.micUID, voiceIsolation: false) { vpMessage = $0 }
        vpRecording = true
        vpCountdown = 5
        Task { @MainActor in
            for sec in stride(from: 4, through: 0, by: -1) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard vpRecording else { return }
                vpCountdown = sec
            }
            let (wav, _, _) = vpRecorder.stop()
            vpRecording = false
            vpBusy = true
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("shuoxie-vp-\(UUID().uuidString).wav")
            defer { vpBusy = false; try? FileManager.default.removeItem(at: tmp) }
            do {
                try wav.write(to: tmp)
                let res = try await localASR.enrollVoiceprint(wavURLs: [tmp], hfMirror: st.settings.hfMirror) { vpMessage = $0 }
                vpMessage = String(format: "声纹录入成功（%.1f 秒）", res.seconds)
            } catch {
                vpMessage = "声纹录入失败：\(error.localizedDescription)"
            }
        }
    }

    private func enrollFromHistory() {
        let urls = st.history
            .filter { $0.duration >= 2.5 && !$0.raw.isEmpty }
            .compactMap { $0.audioFile.map { st.recordingsDir.appendingPathComponent($0) } }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .prefix(5)
        let list = Array(urls)
        guard !list.isEmpty else { vpMessage = "历史里没有足够长的录音"; return }
        vpBusy = true
        vpMessage = ""
        Task { @MainActor in
            defer { vpBusy = false }
            do {
                let res = try await localASR.enrollVoiceprint(wavURLs: list, hfMirror: st.settings.hfMirror) { vpMessage = $0 }
                vpMessage = String(format: "已从 %d 条录音提取声纹（%.1f 秒）", list.count, res.seconds)
            } catch {
                vpMessage = "提取失败：\(error.localizedDescription)"
            }
        }
    }

    private var isLocalBusy: Bool {
        switch localASR.state {
        case .loading, .installing: return true
        default: return false
        }
    }
}

private struct ShortcutRow: View {
    let title: String
    @Binding var sc: Shortcut
    let hotkeys: HotkeyManager
    @State private var recording = false

    var body: some View {
        LabeledContent(title) {
            Button(recording ? "按下新的快捷键…（Esc 放弃）" : sc.display) {
                guard hotkeys.running else { return }
                recording = true
                hotkeys.capture = { new in
                    recording = false
                    if let new { sc = new }
                }
            }
            .help(hotkeys.running ? "点击后按下新的快捷键" : "先开启辅助功能权限")
        }
    }
}

/// 从 Typeless 的本机历史里学常用词，用户点了才读
private struct TypelessImportRow: View {
    @State private var note = HabitStore.shared.hasImported ? "已经学过，可以再学一次更新。" : "用过 Typeless 的话，可以让 noType 先学会你常说的词。只在本机数词，不上传，也不改动它的文件。"
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(busy ? "正在学…" : "从 Typeless 历史学习常用词") {
                busy = true
                DispatchQueue.global(qos: .userInitiated).async {
                    let n = HabitStore.shared.importTypeless()
                    DispatchQueue.main.async { busy = false; note = n > 0 ? "学到 \(n) 个常用词，下次说话就会用上。" : "没读到可以学的内容。" }
                }
            }.disabled(busy)
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }
}
