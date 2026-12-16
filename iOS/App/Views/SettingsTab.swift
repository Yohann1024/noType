import SwiftUI

struct SettingsTab: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var coordinator: DictationCoordinator

    private let languages: [(id: String, name: String)] = [
        ("zh-CN", "中文（普通话）"),
        ("en-US", "English (US)"),
        ("ja-JP", "日本語"),
        ("ko-KR", "한국어"),
    ]

    private let translateTargets = ["英语", "中文", "日语", "韩语", "法语", "德语"]

    var body: some View {
        NavigationStack {
            Form {
                Section("AI 整理模型（DeepSeek）") {
                    SecureField("DeepSeek API Key（sk-...）", text: $store.settings.deepseekKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Picker("模型", selection: $store.settings.deepseekModel) {
                        Text("deepseek-flash（极速推荐）").tag("deepseek-flash")
                        Text("deepseek-v4-pro").tag("deepseek-v4-pro")
                        Text("deepseek-chat").tag("deepseek-chat")
                    }

                    TextField("API Base URL", text: $store.settings.deepseekBase)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }

                Section {
                    Picker("语音识别引擎", selection: $store.settings.asrBackend) {
                        ForEach(IOSASRBackend.allCases) { b in
                            Text(b.title).tag(b)
                        }
                    }

                    if store.settings.asrBackend == .cohereCloud {
                        SecureField("Cohere API Key", text: $store.settings.cohereKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Cohere 模型", text: $store.settings.cohereModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Picker("口述语言", selection: $store.settings.language) {
                        ForEach(languages, id: \.id) { l in
                            Text(l.name).tag(l.id)
                        }
                    }

                    Picker("翻译目标语言", selection: $store.settings.translateTarget) {
                        ForEach(translateTargets, id: \.self) { t in
                            Text(t).tag(t)
                        }
                    }
                } header: {
                    Text("语音转写")
                } footer: {
                    Text("默认使用 iPhone 本地离线语音识别（Apple Speech On-Device），0 延迟出实时字幕、免费且无需额外配置。")
                }

                Section("智能整理与自学习") {
                    Picker("听写呈现方式", selection: $store.settings.outputMode) {
                        ForEach(DictationOutputMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    Toggle("AI 去口头语与中途改口", isOn: $store.settings.polish)
                    Toggle("自动分点排版（1. 2. 3.）", isOn: $store.settings.autoFormat)
                    Toggle("纠正后自动收录词典", isOn: $store.settings.autoLearnDict)
                    Toggle("自动学习个人文风", isOn: $store.settings.autoLearnStyle)
                    Toggle("口述行程自动写日历/提醒", isOn: $store.settings.autoMemorySchedule)
                }

                Section("提示音与触感") {
                    Toggle("极简提示音", isOn: $store.settings.sounds)
                    Toggle("轻触觉反馈", isOn: $store.settings.haptics)
                    HStack {
                        Button("试听开始音") { Feedback.start() }
                        Spacer()
                        Button("试听结束音") { Feedback.stop() }
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. 打开系统「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」")
                        Text("2. 选择「noType」，然后点进去打开「允许完全访问」")
                        Text("3. 回到 noType 首页点「激活键盘语音」，切到微信点地球键 🌐 切换到 noType 键盘即可直接说话上屏")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                    Button("前往 iOS 系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } header: {
                    Text("在微信等任意 App 里使用 noType 键盘")
                }
            }
            .navigationTitle("设置")
        }
    }
}
