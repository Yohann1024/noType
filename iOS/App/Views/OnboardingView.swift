import SwiftUI

/// 首次引导。一屏只做一件事，做完自动识别；中途退出下次接着走
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, mic, keyboard, key, job, tryIt }
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var coordinator: DictationCoordinator
    @State private var micOK = SpeechEngine.micAuthorized && SpeechEngine.speechAuthorized
    @State private var micDenied = false
    @State private var keyboardOK = KeyboardStatus.enabled
    @Environment(\.scenePhase) private var scene

    private var step: Step { Step(rawValue: store.settings.onboardingStep) ?? .welcome }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if step == .welcome { BrandLogoView(size: 72, cornerRadius: 18).padding(.bottom, 28).padding(.top, 60) }
                    Text(title).font(.system(size: 32, weight: .bold)).foregroundStyle(Theme.text).lineSpacing(3).accessibilityAddTraits(.isHeader)
                    Text(detail).font(.system(size: 16)).foregroundStyle(Theme.sub).lineSpacing(4).padding(.top, 12).padding(.bottom, 26)
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.top, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            bottom.padding(.horizontal, 24).padding(.bottom, 14)
        }
        .background(Theme.page.ignoresSafeArea())
        .onChange(of: scene) { _, p in
            guard p == .active else { return }
            micOK = SpeechEngine.micAuthorized && SpeechEngine.speechAuthorized
            keyboardOK = KeyboardStatus.enabled
        }
    }

    private var topBar: some View {
        HStack {
            if step != .welcome {
                Button { go(-1) } label: { Image(systemName: "chevron.left").font(.system(size: 19, weight: .medium)).foregroundStyle(Theme.text).frame(width: 44, height: 44) }
                    .buttonStyle(.plain).accessibilityLabel("上一步")
                Spacer()
                HStack(spacing: 6) {
                    ForEach(1..<Step.allCases.count, id: \.self) { i in
                        Capsule().fill(i <= step.rawValue ? Theme.ink : Theme.line).frame(width: i == step.rawValue ? 20 : 8, height: 5)
                    }
                }.accessibilityElement().accessibilityLabel("第 \(step.rawValue) 步，共 \(Step.allCases.count - 1) 步")
                Spacer()
                Button("跳过") { next() }.font(.system(size: 16)).foregroundStyle(Theme.sub).frame(width: 44, height: 44).opacity(step == .tryIt ? 0 : 1).disabled(step == .tryIt)
            }
        }.padding(.horizontal, 12).frame(height: 48)
    }

    private var title: String {
        switch step {
        case .welcome: return "按住说，\n松开就是字。"
        case .mic: return "让 noType\n听得见你"
        case .keyboard: return "装上键盘，\n哪里都能说"
        case .key: return "让它把话\n整理成文字"
        case .job: return "你是做什么的？"
        case .tryIt: return "说一句试试"
        }
    }

    private var detail: String {
        switch step {
        case .welcome: return "口头语、说错改口，都会自动整理好。跟着设置一遍，几步就好。"
        case .mic: return "需要麦克风和语音识别两个权限。只在你点了说话以后才会录成文字。"
        case .keyboard: return "装好后，在微信、备忘录这些应用里都能直接说话。"
        case .key: return "整理、翻译和代写用的是你自己的 DeepSeek 账号。跳过也能用，但出来的是没整理过的原话。"
        case .job: return "告诉我你的行业，专业词会听得更准。不想填就跳过，以后在「我的」里也能填。"
        case .tryIt: return "照着念，或者随便说点什么。"
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: EmptyView()
        case .mic:
            if micOK { done("权限已开启") }
            else if micDenied {
                Text("权限被关掉了。到系统设置里打开「麦克风」和「语音识别」，再回来就行。").font(.system(size: 15)).foregroundStyle(Theme.text)
            }
        case .keyboard: KeyboardSteps()
        case .key: KeyField()
        case .job: OccupationEditor()
        case .tryIt:
            VStack(alignment: .leading, spacing: 18) {
                CardGroup {
                    Text("「那个，我们明天下午三点，哦不对，四点开会，嗯，记得带上合同。」").font(.system(size: 18)).foregroundStyle(Theme.text).lineSpacing(5)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
                if !coordinator.lastOutput.isEmpty && coordinator.phase == .idle {
                    Text("整理后").font(.system(size: 14)).foregroundStyle(Theme.sub)
                    Text(coordinator.lastOutput).font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.text).textSelection(.enabled)
                }
            }
        }
    }

    private func done(_ t: String) -> some View {
        Label(t, systemImage: "checkmark.circle.fill").font(.system(size: 17, weight: .medium)).foregroundStyle(Theme.text)
    }

    @ViewBuilder private var bottom: some View {
        switch step {
        case .welcome: InkButton(title: "开始设置") { next() }
        case .mic:
            if micOK { InkButton(title: "继续") { next() } }
            else if micDenied { InkButton(title: "去系统设置") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } } }
            else {
                InkButton(title: "允许") {
                    Task {
                        let p = await SpeechEngine.requestPermissions()
                        micOK = p.mic && p.speech
                        micDenied = !micOK
                        if micOK { next() }
                    }
                }
            }
        case .keyboard: if keyboardOK { InkButton(title: "继续") { next() } }
        case .key: InkButton(title: "继续", enabled: !store.settings.deepseekKey.isEmpty) { next() }
        case .job: InkButton(title: "继续", enabled: true) { next() }
        case .tryIt:
            VStack(spacing: 12) {
                VoicePanel(modes: false)
                if coordinator.phase == .idle {
                    if coordinator.lastOutput.isEmpty {
                        Button("以后再试", action: finish).font(.system(size: 16)).foregroundStyle(Theme.sub).frame(height: 44)
                    } else { InkButton(title: "开始使用", action: finish) }
                }
            }
        }
    }

    private func go(_ d: Int) { withAnimation(.easeOut(duration: 0.2)) { store.settings.onboardingStep = min(Step.allCases.count - 1, max(0, step.rawValue + d)) } }

    private func next() {
        // 试说页别带着上次的结果
        if step == .job { coordinator.lastOutput = "" }
        go(1)
    }

    private func finish() {
        store.settings.onboardingDone = true
        coordinator.armForKeyboard(silent: true)
    }
}
