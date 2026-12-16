import SwiftUI
import AVFoundation

/// 首次引导：一屏只做一件事，做好了自动打勾；中途退出下次接着走
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, permissions, key, job, tryIt }
    @ObservedObject var st = AppState.shared
    @ObservedObject var localASR = LocalASR.shared
    @State private var axOK = Permissions.accessibility
    @State private var micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var fnOK = !Permissions.isSystemFnConflict
    @State private var tryText = ""
    @State private var engineError = ""
    @FocusState private var tryFocused: Bool
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var step: Step { Step(rawValue: st.settings.onboardingStep) ?? .welcome }
    private var usesFn: Bool { st.settings.scDictate.mods & Shortcut.fn != 0 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if step != .welcome {
                    ForEach(1..<Step.allCases.count, id: \.self) { i in
                        Capsule().fill(Color.primary.opacity(i <= step.rawValue ? 0.85 : 0.12)).frame(width: i == step.rawValue ? 22 : 8, height: 5)
                    }
                }
            }
            .frame(height: 56).accessibilityElement().accessibilityLabel("第 \(step.rawValue) 步，共 \(Step.allCases.count - 1) 步")

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if step == .welcome { BrandLogoView(size: 72).padding(.bottom, 26).padding(.top, 40) }
                    Text(title).font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(detail).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(4).padding(.top, 10).padding(.bottom, 24)
                    content
                }
                .frame(maxWidth: 480, alignment: .leading).frame(maxWidth: .infinity).padding(.vertical, 10)
            }

            HStack {
                if step != .welcome { Button("上一步") { go(-1) }.buttonStyle(.plain).foregroundStyle(.secondary) }
                Spacer()
                if step == .key || step == .job { Button("跳过") { go(1) }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, 14) }
                Button(action: primary) {
                    Text(primaryTitle).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .padding(.horizontal, 26).frame(height: 40).background(Capsule().fill(Color.primary.opacity(primaryEnabled ? 1 : 0.3)))
                }
                .buttonStyle(.plain).disabled(!primaryEnabled).keyboardShortcut(step == .tryIt ? nil : .defaultAction)
            }
            .frame(maxWidth: 480).padding(.vertical, 22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: prepareEngine)
        .onReceive(timer) { _ in
            axOK = Permissions.accessibility
            micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            fnOK = !Permissions.isSystemFnConflict
        }
    }

    private var title: String {
        switch step {
        case .welcome: return "按住说，松开就是字。"
        case .permissions: return "先开两个权限"
        case .key: return "让它把话整理成文字"
        case .job: return "你是做什么的？"
        case .tryIt: return "说一句试试"
        }
    }

    private var detail: String {
        switch step {
        case .welcome: return "在任何应用里按住 \(st.settings.scDictate.display) 说话，松开就打进去。口头语、说错改口，都会自动整理好。"
        case .permissions: return "开好后这里会自动打勾。"
        case .key: return "整理、翻译和代写用的是你自己的 DeepSeek 账号。跳过也能用，但出来的是没整理过的原话。"
        case .job: return "告诉我你的行业，专业词会写得更准。不想填就跳过，以后在设置里也能填。"
        case .tryIt: return "按住 \(st.settings.scDictate.display)，念下面这句，松开。"
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: engineRow
        case .permissions:
            SoftCard(padding: 4) {
                VStack(spacing: 0) {
                    check(micOK, "麦克风", "听你说话") {
                        AVCaptureDevice.requestAccess(for: .audio) { ok in if !ok { DispatchQueue.main.async { Permissions.openSettings("Privacy_Microphone") } } }
                    }
                    Divider().opacity(0.5)
                    check(axOK, "辅助功能", "识别快捷键，把字打进别的应用") {
                        Permissions.promptAccessibility()
                        Permissions.openSettings("Privacy_Accessibility")
                    }
                    if usesFn {
                        Divider().opacity(0.5)
                        check(fnOK, "让出 Fn 键", "不然按 Fn 会弹出表情面板") {
                            Permissions.disableSystemFnAction()
                            fnOK = !Permissions.isSystemFnConflict
                        }
                    }
                }
            }
        case .key: KeyEditor()
        case .job: OccupationEditor()
        case .tryIt:
            VStack(alignment: .leading, spacing: 14) {
                Text("「那个，我们明天下午三点，哦不对，四点开会，嗯，记得带上合同。」").font(.system(size: 15)).lineSpacing(4)
                TextEditor(text: $tryText).font(.system(size: 16)).scrollContentBackground(.hidden).focused($tryFocused).padding(12).frame(height: 120)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .onAppear { tryFocused = true }
                engineRow
            }
        }
    }

    @ViewBuilder private var engineRow: some View {
        if st.settings.asrBackend == .local {
            HStack(spacing: 10) {
                switch localASR.state {
                case .ready: Image(systemName: "checkmark.circle.fill"); Text("本机识别已就绪")
                case .loading(let m), .installing(let m): ProgressView().controlSize(.small); Text(m)
                case .error(let m):
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    Text(m).lineLimit(3)
                    Button("重试", action: prepareEngine)
                default: ProgressView().controlSize(.small); Text("正在准备本机识别，第一次要下载约 565 MB")
                }
            }
            .font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }

    private func check(_ ok: Bool, _ name: String, _ why: String, fix: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(ok ? Color.primary : Color.secondary.opacity(0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 14, weight: .medium))
                Text(why).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok { Button("开启", action: fix) }
        }
        .padding(12)
    }

    private var primaryTitle: String {
        switch step {
        case .welcome: return "开始设置"
        case .tryIt: return "开始使用"
        default: return "继续"
        }
    }

    private var primaryEnabled: Bool {
        switch step {
        case .permissions: return micOK && axOK
        case .key: return !st.settings.deepseekKey.isEmpty
        default: return true
        }
    }

    private func primary() {
        if step == .tryIt { st.settings.onboardingDone = true } else { go(1) }
    }

    private func go(_ d: Int) {
        withAnimation(.easeOut(duration: 0.18)) { st.settings.onboardingStep = min(Step.allCases.count - 1, max(0, step.rawValue + d)) }
    }

    /// 趁用户看引导时就把识别环境装好、模型下好
    private func prepareEngine() {
        guard st.settings.asrBackend == .local, !localASR.state.isReady else { return }
        if case .loading = localASR.state { return }
        if case .installing = localASR.state { return }
        Task { try? await localASR.loadModel(modelID: st.settings.localASRModel, hfMirror: st.settings.hfMirror) }
    }
}

/// 填 DeepSeek key，当场测能不能用
struct KeyEditor: View {
    @ObservedObject var st = AppState.shared
    @State private var checking = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SecureField("粘贴 DeepSeek API key", text: $st.settings.deepseekKey).textFieldStyle(.roundedBorder).controlSize(.large)
                .onChange(of: st.settings.deepseekKey) { _, _ in result = nil }
            HStack {
                Link("去哪里拿 key", destination: URL(string: "https://platform.deepseek.com/api_keys")!)
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                Button("测一下能不能用", action: check).disabled(st.settings.deepseekKey.isEmpty || checking)
            }
            if let result {
                Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(result.ok ? Color.primary : Color.red)
            }
        }
    }

    private func check() {
        st.settings.deepseekKey = st.settings.deepseekKey.trimmingCharacters(in: .whitespacesAndNewlines)
        checking = true
        Task { @MainActor in
            do {
                _ = try await DeepSeek.chat(system: "只回复：好", user: "测试", fast: true, settings: st.settings)
                result = (true, "可以用了")
                await OccupationVocabulary.shared.refreshIfNeeded()
            } catch { result = (false, error.localizedDescription) }
            checking = false
        }
    }
}

/// 职业：常见职业点一下，或自己写（引导和设置共用）
struct OccupationEditor: View {
    @ObservedObject var st = AppState.shared
    @ObservedObject private var vocab = OccupationVocabulary.shared
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("比如：短视频运营、牙科医生", text: $draft).textFieldStyle(.roundedBorder).controlSize(.large).onSubmit(save)
                if draft.trimmingCharacters(in: .whitespaces) != st.settings.occupation { Button("确定", action: save) }
            }
            WrapLayout(spacing: 6) {
                ForEach(OccupationVocabulary.suggestions, id: \.self) { job in
                    let on = draft == job
                    Button { draft = on ? "" : job; save() } label: {
                        Text(job).font(.system(size: 12.5)).foregroundStyle(on ? Color(nsColor: .windowBackgroundColor) : Color.primary)
                            .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(Color.primary.opacity(on ? 0.9 : 0.07)))
                    }.buttonStyle(.plain)
                }
            }
            if vocab.isGenerating {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在准备行业词…") }.font(.system(size: 12.5)).foregroundStyle(.secondary)
            } else if vocab.failed && vocab.needsUpdate {
                Button("行业词没生成成功，点这里重试") { Task { await vocab.refreshIfNeeded() } }
            } else if !st.settings.occupationTerms.isEmpty && !vocab.needsUpdate {
                Text("已准备 \(st.settings.occupationTerms.count) 个行业词，点一下可以去掉").font(.system(size: 12.5)).foregroundStyle(.secondary)
                WrapLayout(spacing: 5) {
                    ForEach(st.settings.occupationTerms, id: \.self) { t in
                        Button { st.settings.occupationTerms.removeAll { $0 == t } } label: {
                            Text(t).font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color.primary.opacity(0.06)))
                        }.buttonStyle(.plain).help("去掉")
                    }
                }
            } else if !st.settings.occupation.isEmpty && st.settings.deepseekKey.isEmpty {
                Text("填好 DeepSeek key 后，会自动准备这一行的专业词。").font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
        }
        .onAppear { draft = st.settings.occupation; Task { await vocab.refreshIfNeeded() } }
        .onDisappear(perform: save)
    }

    private func save() {
        let job = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if job != st.settings.occupation { st.settings.occupation = job }
        Task { await vocab.refreshIfNeeded() }
    }
}

struct WrapLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 400
        return CGSize(width: w, height: place(subviews, w).1)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, b.width).0) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
    private func place(_ s: Subviews, _ w: CGFloat) -> ([CGPoint], CGFloat) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, pts: [CGPoint] = []
        for v in s {
            let z = v.sizeThatFits(.unspecified)
            if x > 0, x + z.width > w { x = 0; y += row + spacing; row = 0 }
            pts.append(CGPoint(x: x, y: y)); x += z.width + spacing; row = max(row, z.height)
        }
        return (pts, y + row)
    }
}
