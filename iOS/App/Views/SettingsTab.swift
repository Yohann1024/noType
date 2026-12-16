import SwiftUI

let spokenLanguages: [(id: String, name: String)] = [("zh-CN", "中文（普通话）"), ("en-US", "English (US)"), ("ja-JP", "日本語"), ("ko-KR", "한국어")]
let targetLanguages = ["英语", "简体中文", "繁体中文", "日语", "韩语", "法语", "德语", "西班牙语", "葡萄牙语", "意大利语", "俄语", "阿拉伯语", "越南语", "泰语"]

struct SettingsPage: View {
    @EnvironmentObject var store: AppStore
    @State private var pickLanguage = false

    var body: some View {
        SubPage(title: "设置") {
            SectionHead(icon: "keyboard", title: "键盘")
            CardGroup {
                NavigationLink { KeyboardGuidePage() } label: { CardRow(title: "noType 键盘", value: KeyboardStatus.enabled ? "已添加" : "未添加") }.buttonStyle(.plain)
                CardLine()
                toggle("触感反馈", $store.settings.haptics)
                CardLine()
                toggle("提示音", $store.settings.sounds)
            }
            SectionHead(icon: "globe", title: "语言")
            CardGroup {
                Button { pickLanguage = true } label: {
                    CardRow(title: "我说的语言", value: spokenLanguages.first { $0.id == store.settings.language }?.name ?? "")
                }.buttonStyle(.plain)
                CardLine()
                NavigationLink { TranslateTargetsPage() } label: { CardRow(title: "翻译成", value: store.settings.translateTargets.joined(separator: "、")) }.buttonStyle(.plain)
            }
            FootNote("在键盘上按住麦克风，滑到语言上松手就能翻译。")
            SectionHead(icon: "sparkles", title: "AI")
            CardGroup {
                NavigationLink { AIServicePage() } label: { CardRow(title: "AI 服务", value: store.settings.deepseekKey.isEmpty ? "未填写" : "已填写") }.buttonStyle(.plain)
                CardLine()
                NavigationLink { AdvancedPage() } label: { CardRow(title: "更多选项") }.buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $pickLanguage) {
            PickSheet(title: "我说的语言", options: spokenLanguages, selected: [store.settings.language]) { store.settings.language = $0 }.presentationDetents([.medium])
        }
    }
}

private func toggle(_ t: String, _ b: Binding<Bool>) -> some View {
    Toggle(t, isOn: b).font(.system(size: 16)).foregroundStyle(Theme.text).tint(Theme.ink).padding(.horizontal, 16).frame(height: 54)
}

/// 翻译目标：最多 3 个，顺序就是键盘扇面上的顺序
struct TranslateTargetsPage: View {
    @EnvironmentObject var store: AppStore
    @State private var adding = false

    var body: some View {
        let list = store.settings.translateTargets
        SubPage(title: "翻译成") {
            TranslateFan(targets: list, pick: list.count / 2, width: 320)
                .frame(height: 112, alignment: .top).clipped()
                .frame(maxWidth: .infinity).background(Theme.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(10).background(Theme.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.vertical, 16).accessibilityHidden(true)
            CardGroup {
                ForEach(Array(list.enumerated()), id: \.element) { i, t in
                    HStack(spacing: 4) {
                        Text(t).font(.system(size: 16)).foregroundStyle(Theme.text)
                        Spacer()
                        if i > 0 { icon("arrow.up", "上移") { store.settings.translateTargets.swapAt(i, i - 1) } }
                        if list.count > 1 { icon("minus.circle", "移除") { store.settings.translateTargets.remove(at: i); sync() } }
                    }.padding(.leading, 16).padding(.trailing, 6).frame(height: 54)
                    CardLine()
                }
                Button { adding = true } label: {
                    Text("添加语言").font(.system(size: 16)).foregroundStyle(list.count < 3 ? Theme.link : Theme.faint)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).frame(height: 54).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(list.count >= 3)
            }
            FootNote("最多 3 个。")
        }
        .sheet(isPresented: $adding) {
            PickSheet(title: "添加语言", options: targetLanguages.map { ($0, $0) }, selected: list) {
                if !store.settings.translateTargets.contains($0) { store.settings.translateTargets.append($0); sync() }
            }
        }
    }

    private func sync() {
        if !store.settings.translateTargets.contains(store.settings.translateTarget), let f = store.settings.translateTargets.first { store.settings.translateTarget = f }
    }

    private func icon(_ n: String, _ l: String, _ act: @escaping () -> Void) -> some View {
        Button { withAnimation { act() } } label: { Image(systemName: n).font(.system(size: 16)).foregroundStyle(Theme.sub).frame(width: 44, height: 44) }.buttonStyle(.plain).accessibilityLabel(l)
    }
}

struct AIServicePage: View {
    @State private var showMore = false
    @EnvironmentObject var store: AppStore
    var body: some View {
        SubPage(title: "AI 服务") {
            Text("整理文字、翻译和代写用的是你自己的 DeepSeek 账号，费用直接付给 DeepSeek。").font(.system(size: 14)).foregroundStyle(Theme.sub)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14)
            KeyField()
            DisclosureGroup("用别的模型或接口", isExpanded: $showMore) {
                VStack(spacing: 10) {
                    LabeledField(label: "模型", text: $store.settings.deepseekModel)
                    LabeledField(label: "接口地址", text: $store.settings.deepseekBase)
                }.padding(.top, 10)
            }.font(.system(size: 15)).tint(Theme.sub).foregroundStyle(Theme.sub).padding(.top, 24)
        }
    }
}

struct LabeledField: View {
    let label: String
    @Binding var text: String
    var body: some View {
        HStack {
            Text(label).font(.system(size: 16)).foregroundStyle(Theme.text)
            TextField(label, text: $text).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled().font(.system(size: 15)).foregroundStyle(Theme.sub)
        }.padding(.horizontal, 16).frame(height: 52).background(Theme.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// 填 key 并当场验证能不能用
struct KeyField: View {
    @EnvironmentObject var store: AppStore
    @State private var checking = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SecureField("粘贴 DeepSeek API key", text: $store.settings.deepseekKey)
                .textInputAutocapitalization(.never).autocorrectionDisabled().font(.system(size: 16))
                .padding(.horizontal, 16).frame(height: 54)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                .onChange(of: store.settings.deepseekKey) { _, _ in result = nil }
            HStack {
                Link("去哪里拿 key", destination: URL(string: "https://platform.deepseek.com/api_keys")!).foregroundStyle(Theme.link)
                Spacer()
                if checking { ProgressView() }
                else { Button("测一下能不能用", action: check).foregroundStyle(store.settings.deepseekKey.isEmpty ? Theme.faint : Theme.link).disabled(store.settings.deepseekKey.isEmpty) }
            }.font(.system(size: 15))
            if let result {
                Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.circle").font(.system(size: 14)).foregroundStyle(result.ok ? Theme.text : .red)
            }
        }
    }

    private func check() {
        store.settings.deepseekKey = store.settings.deepseekKey.trimmingCharacters(in: .whitespacesAndNewlines)
        checking = true
        Task { @MainActor in
            do {
                _ = try await DeepSeekClient.chat(system: "只回复：好", user: "测试", fast: true, settings: store.settings)
                result = (true, "可以用了")
                await OccupationVocabulary.shared.refreshIfNeeded()
            } catch { result = (false, error.localizedDescription) }
            checking = false
        }
    }
}

struct AdvancedPage: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        SubPage(title: "更多选项") {
            SectionHead(icon: "text.alignleft", title: "整理")
            CardGroup {
                toggle("去口头语，处理改口", $store.settings.polish); CardLine()
                toggle("多个要点自动分点", $store.settings.autoFormat); CardLine()
                toggle("改过的错字记进词典", $store.settings.autoLearnDict); CardLine()
                toggle("学习我的文风", $store.settings.autoLearnStyle)
            }
            SectionHead(icon: "waveform", title: "语音识别")
            CardGroup {
                ForEach(Array(IOSASRBackend.allCases.enumerated()), id: \.element) { i, b in
                    if i > 0 { CardLine() }
                    Button { store.settings.asrBackend = b } label: {
                        HStack {
                            Text(b.title).font(.system(size: 16)).foregroundStyle(Theme.text)
                            Spacer()
                            if store.settings.asrBackend == b { Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.text) }
                        }.padding(.horizontal, 16).frame(height: 54).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if store.settings.asrBackend == .cohereCloud {
                VStack(spacing: 10) {
                    SecureField("Cohere API key", text: $store.settings.cohereKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.system(size: 16)).padding(.horizontal, 16).frame(height: 52).background(Theme.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    LabeledField(label: "模型", text: $store.settings.cohereModel)
                }.padding(.top, 10)
            }
        }
    }
}

struct KeyboardGuidePage: View {
    var body: some View {
        SubPage(title: "noType 键盘") { KeyboardSteps().padding(.top, 20) }
    }
}

/// 添加键盘的步骤，做完一步自动打勾
struct KeyboardSteps: View {
    @State private var enabled = KeyboardStatus.enabled
    @State private var full = KeyboardStatus.fullAccess
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            CardGroup {
                step(1, "点下面的按钮，进「键盘」", done: enabled); CardLine()
                step(2, "打开「noType」", done: enabled); CardLine()
                step(3, "打开「允许完全访问」", done: full)
            }
            Text("键盘要用完全访问才能和 noType 传录音结果。它不会记录你打的字。").font(.system(size: 13)).foregroundStyle(Theme.sub)
            InkButton(title: "去系统设置") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
            if enabled && !full {
                Text("开好后，在任意输入框按住 🌐 切到 noType 一次，第 3 步就会打勾。").font(.system(size: 13)).foregroundStyle(Theme.sub)
            }
        }
        .onReceive(timer) { _ in enabled = KeyboardStatus.enabled; full = KeyboardStatus.fullAccess }
    }

    private func step(_ n: Int, _ t: String, done: Bool) -> some View {
        HStack(spacing: 14) {
            if done { Image(systemName: "checkmark.circle.fill").font(.system(size: 24)).foregroundStyle(Theme.text) }
            else { Text("\(n)").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 24, height: 24).background(Theme.fill, in: Circle()) }
            Text(t).font(.system(size: 16)).foregroundStyle(Theme.text)
            Spacer()
        }.padding(.horizontal, 16).frame(height: 56).accessibilityElement(children: .combine).accessibilityValue(done ? "已完成" : "未完成")
    }
}
