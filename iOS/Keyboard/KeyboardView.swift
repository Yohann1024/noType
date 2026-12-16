import SwiftUI

struct KeyboardView: View {
    @ObservedObject var model: KeyboardBridgeModel
    @State private var deleteTimer: Timer?

    var body: some View {
        VStack(spacing: 10) {
            topBar
            centerStage
            bottomBar
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).opacity(0.65))
    }

    // MARK: - 顶部：品牌 + 模式切换
    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                keyboardLogo
                Text("noType")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                if model.bridge.isBackgroundAlive {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                }
            }

            Spacer()

            HStack(spacing: 4) {
                ForEach(InputMode.allCases) { m in
                    Button {
                        if model.bridge.phase != .recording {
                            model.selectedMode = m
                        }
                    } label: {
                        Text(m.title)
                            .font(.system(size: 12, weight: model.selectedMode == m ? .semibold : .regular))
                            .foregroundStyle(model.selectedMode == m ? Color(.systemBackground) : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                model.selectedMode == m ? Color.primary : Color.primary.opacity(0.07),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var keyboardLogo: some View {
        Group {
            if let path = Bundle.main.path(forResource: "logo", ofType: "png"),
               let img = UIImage(contentsOfFile: path) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.primary
                    Image(systemName: "waveform")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color(.systemBackground))
                }
            }
        }
        .frame(width: 20, height: 20)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    // MARK: - 中间主语音控制区
    @ViewBuilder
    private var centerStage: some View {
        if !model.hasFullAccess {
            VStack(spacing: 6) {
                Image(systemName: "lock.open.trianglebadge.exclamationmark")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                Text("请开启「允许完全访问」")
                    .font(.system(size: 14, weight: .semibold))
                Text("前往 系统设置 → 通用 → 键盘 → noType → 打开允许完全访问，以启用语音直出")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if model.bridge.phase == .recording {
            recordingStage
        } else if model.bridge.phase == .processing {
            processingStage
        } else {
            idleStage
        }
    }

    private var recordingStage: some View {
        VStack(spacing: 8) {
            if !model.bridge.liveText.isEmpty {
                Text(model.bridge.liveText)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            } else {
                Text("正在聆听（\(model.selectedMode.title)）…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                Button {
                    model.tapCancel()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 40)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 3.5) {
                    ForEach(Array(model.waveLevels.enumerated()), id: \.offset) { _, lv in
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: 3, height: max(6, lv * 30))
                            .animation(.easeOut(duration: 0.1), value: lv)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 32)

                Button {
                    model.tapMic()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                        Text("完成")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(Color.red, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var processingStage: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(model.bridge.statusMessage.isEmpty ? "DeepSeek 极速整理中…" : model.bridge.statusMessage)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var idleStage: some View {
        VStack(spacing: 8) {
            // 状态提示或最近历史快捷上屏
            if !model.bridge.statusMessage.isEmpty && model.bridge.phase == .error {
                Text(model.bridge.statusMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if !model.recentTexts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(model.recentTexts.enumerated()), id: \.offset) { _, snippet in
                            Button {
                                model.insert(snippet)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Text(snippet)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(maxWidth: 160)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }

            Button {
                model.tapMic()
            } label: {
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 18, weight: .semibold))
                        Text(model.bridge.isBackgroundAlive ? "点击直接说话" : "点击开始语音输入")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    Text(model.bridge.isBackgroundAlive
                         ? "后台麦克风就绪 · 说完自动整理上屏"
                         : "首次会短暂切到 noType 激活麦克风会话")
                        .font(.system(size: 10))
                        .opacity(0.72)
                }
                .foregroundStyle(Color(.systemBackground))
                .frame(maxWidth: .infinity)
                .frame(height: 68)
                .background(Color.primary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底部工具栏
    private var bottomBar: some View {
        HStack(spacing: 8) {
            if model.needsInputModeSwitchKey {
                keyButton(width: 44) {
                    model.nextKeyboard()
                } content: {
                    Image(systemName: "globe")
                        .font(.system(size: 16))
                }
            }

            keyButton(width: 56) {
                if let latest = model.recentTexts.first {
                    model.insert(latest)
                }
            } content: {
                Text("重贴")
                    .font(.system(size: 13, weight: .medium))
            }

            keyButton(width: nil) {
                model.insert(" ")
            } content: {
                Text("空格")
                    .font(.system(size: 13, weight: .medium))
            }

            keyButton(width: 58) {
                model.insert("\n")
            } content: {
                Text("换行")
                    .font(.system(size: 13, weight: .medium))
            }

            // 退格键（支持轻点与长按连续删除）
            Image(systemName: "delete.left")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
                .frame(width: 52, height: 38)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onTapGesture {
                    model.deleteBackward()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                .onLongPressGesture(minimumDuration: 0.3, pressing: { pressing in
                    if pressing {
                        deleteTimer?.invalidate()
                        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
                            Task { @MainActor in
                                model.deleteBackward()
                            }
                        }
                    } else {
                        deleteTimer?.invalidate()
                        deleteTimer = nil
                    }
                }, perform: {})
        }
    }

    private func keyButton<Content: View>(
        width: CGFloat?,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            content()
                .foregroundStyle(.primary)
                .frame(maxWidth: width == nil ? .infinity : width, minHeight: 38, maxHeight: 38)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
