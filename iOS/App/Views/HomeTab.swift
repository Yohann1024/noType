import SwiftUI

struct HomeTab: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var coordinator: DictationCoordinator
    @EnvironmentObject var memory: MemoryService
    @Environment(\.colorScheme) private var colorScheme

    private var totalChars: Int {
        store.history.reduce(0) { $0 + ($1.correctedText ?? $1.text).count }
    }

    private var savedMinutes: Int {
        max(0, Int(round(Double(totalChars) / 140.0)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    headerRow
                    metricsRow
                    dictationCard
                    keyboardSessionCard
                    if let last = coordinator.lastOutput.nilIfEmpty {
                        lastResultCard(last)
                    }
                    if !store.memoryActions.isEmpty {
                        recentMemorySection
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        BrandLogoView(size: 26, cornerRadius: 7)
                        Text("noType")
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("模式", selection: $store.settings.outputMode) {
                        Text("整段整理").tag(DictationOutputMode.afterFinish)
                        Text("边说边出").tag(DictationOutputMode.liveStreaming)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 164)
                }
            }
            .sheet(isPresented: Binding(
                get: { coordinator.askAnswer != nil },
                set: { if !$0 { coordinator.askAnswer = nil } }
            )) {
                AskAnswerSheet(text: coordinator.askAnswer ?? "") {
                    coordinator.askAnswer = nil
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private var headerRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("说出来，就是好文字")
                    .font(.system(size: 22, weight: .bold))
                Text(store.settings.deepseekKey.isEmpty
                     ? "先去「设置」填 DeepSeek Key 开启 AI 整理与日程记忆"
                     : "\(store.settings.asrBackend == .appleOnDevice ? "iPhone 本地离线转写" : "Cohere 云端") · \(store.settings.deepseekModel)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.top, 2)
    }

    private var metricsRow: some View {
        HStack(spacing: 10) {
            metricTile(value: "\(totalChars)", label: "累计字数")
            metricTile(value: "\(store.history.count)", label: "输入次数")
            metricTile(value: "\(savedMinutes)m", label: "约省时间")
        }
    }

    private func metricTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var dictationCard: some View {
        VStack(spacing: 16) {
            // 模式选择胶囊
            HStack(spacing: 6) {
                ForEach(InputMode.allCases) { m in
                    Button {
                        if coordinator.phase == .idle {
                            coordinator.mode = m
                        }
                    } label: {
                        Text(m.title)
                            .font(.system(size: 13, weight: coordinator.mode == m ? .semibold : .medium))
                            .foregroundStyle(coordinator.mode == m ? Color(.systemBackground) : .secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                coordinator.mode == m ? Color.primary : Color.primary.opacity(0.06),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            // 波形与实时字幕区
            VStack(spacing: 10) {
                if coordinator.phase == .recording {
                    HStack(spacing: 4) {
                        ForEach(Array(coordinator.levels.enumerated()), id: \.offset) { _, lv in
                            Capsule()
                                .fill(Color.primary)
                                .frame(width: 3.5, height: max(6, lv * 36))
                                .animation(.easeOut(duration: 0.08), value: lv)
                        }
                    }
                    .frame(height: 38)

                    if !coordinator.liveText.isEmpty {
                        Text(coordinator.liveText)
                            .font(.system(size: 15))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        Text("正在聆听…说完点停止自动整理")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                } else if coordinator.phase == .processing {
                    ProgressView()
                        .controlSize(.regular)
                        .frame(height: 38)
                    Text("DeepSeek 整理与排版中…")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                } else {
                    Text(modeHint(coordinator.mode))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(minHeight: 38)
                }
            }
            .padding(.horizontal, 8)

            // 主麦克风按钮
            HStack(spacing: 22) {
                if coordinator.phase == .recording {
                    Button {
                        coordinator.cancel()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 48, height: 48)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    switch coordinator.phase {
                    case .idle:
                        coordinator.start(mode: coordinator.mode, fromKeyboard: false)
                    case .recording:
                        coordinator.finish()
                    case .processing:
                        break
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(coordinator.phase == .recording ? Color.red : Color.primary)
                            .frame(width: 72, height: 72)
                            .shadow(color: (coordinator.phase == .recording ? Color.red : Color.primary).opacity(0.22), radius: 14, y: 6)

                        if coordinator.phase == .processing {
                            ProgressView()
                                .tint(Color(.systemBackground))
                        } else {
                            Image(systemName: coordinator.phase == .recording ? "stop.fill" : "mic.fill")
                                .font(.system(size: coordinator.phase == .recording ? 22 : 26, weight: .semibold))
                                .foregroundStyle(coordinator.phase == .recording ? .white : Color(.systemBackground))
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(coordinator.phase == .processing)

                if coordinator.phase == .recording {
                    // 占位让主按钮视觉居中
                    Color.clear.frame(width: 48, height: 48)
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var keyboardSessionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(coordinator.isKeyboardArmed ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iOS 语音键盘（微信 / 任意 App 直出）")
                        .font(.system(size: 14, weight: .semibold))
                    Text(coordinator.isKeyboardArmed
                         ? "后台麦克风会话已就绪，切到微信等应用直接点键盘说话"
                         : "先点「激活键盘语音」，再切到微信即可免跳转直接说")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    if coordinator.isKeyboardArmed {
                        coordinator.disarmForKeyboard()
                    } else {
                        coordinator.armForKeyboard()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: coordinator.isKeyboardArmed ? "bolt.fill" : "mic.badge.plus")
                        Text(coordinator.isKeyboardArmed ? "后台语音已就绪" : "激活键盘语音")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(coordinator.isKeyboardArmed ? Color.green : Color(.systemBackground))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        coordinator.isKeyboardArmed ? Color.green.opacity(0.14) : Color.primary,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text("开启键盘权限")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func lastResultCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("最近一条成品")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = text
                    coordinator.showToast("已复制到剪贴板")
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                }
            }
            Text(text)
                .font(.system(size: 14))
                .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var recentMemorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("刚自动同步的日程与提醒")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 4)

            ForEach(store.memoryActions.prefix(3)) { act in
                HStack(spacing: 12) {
                    Image(systemName: act.kind.icon)
                        .font(.system(size: 16))
                        .foregroundStyle(act.undone ? Color.secondary : (act.kind == .cancelledEvent ? Color.orange : Color.primary))
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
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
                            Text(act.detail)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if !act.undone && act.kind != .updatedEvent {
                        Button(act.kind == .cancelledEvent ? "恢复" : "撤销") {
                            memory.undo(act)
                        }
                        .font(.system(size: 12, weight: .medium))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    } else if act.undone {
                        Text("已撤销")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(13)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func modeHint(_ m: InputMode) -> String {
        switch m {
        case .dictate:
            return "去口头语、自动执行中途改口、智能分点排版，\n顺带把行程写入 iPhone 日历与提醒事项"
        case .ask:
            return "说「帮我写一封礼貌婉拒的微信」或直接语音提问"
        case .translate:
            return "说中文（或其他语言），自动清理口语后译成\(store.settings.translateTarget)"
        }
    }
}

private struct AskAnswerSheet: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.system(size: 16))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .navigationTitle("AI 回答")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭", action: onClose)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("复制") {
                        UIPasteboard.general.string = text
                        DictationCoordinator.shared.showToast("已复制到剪贴板")
                    }
                }
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
