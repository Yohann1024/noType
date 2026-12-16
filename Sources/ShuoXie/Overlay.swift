import AppKit
import SwiftUI

final class OverlayModel: ObservableObject {
    enum State: Equatable { case hidden, recording, processing, message(String, isError: Bool), learned(LearnedNotice) }
    @Published var state = State.hidden
    @Published var mode = Mode.dictate
    @Published var handsFree = false
    @Published var liveText = ""
    @Published var elapsedSeconds: Int = 0
    @Published var levels = [CGFloat](repeating: 0.08, count: 14)
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onUndoLearned: ((LearnedNotice) -> Void)?

    func push(level: Float) {
        // 对低音量耳语（Whisper Mode）做非线性对数增益，让轻声说话也有流畅灵动的波形反馈
        let boosted = level < 0.03 ? (level * 18.0) : (level * 9.0)
        let v = min(1, max(0.08, CGFloat(boosted)))
        levels.removeFirst()
        levels.append(v)
    }
}

private struct PillView: View {
    @ObservedObject var m: OverlayModel

    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            if m.state == .recording && !m.liveText.isEmpty {
                Text(m.liveText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: 460)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.84)))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if case .learned(let n) = m.state {
                LearnedCard(notice: n, onUndo: n.habit.isEmpty ? { m.onUndoLearned?(n) } : nil)
                    .transition(.opacity)
            } else {
            HStack(spacing: 10) {
                switch m.state {
                case .hidden, .learned:
                    EmptyView()
                case .recording:
                    if m.handsFree {
                        Button(action: { m.onCancel?() }) { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                            .buttonStyle(CircleButton(fill: Color.white.opacity(0.18)))
                    }
                    if m.mode != .dictate {
                        Text(m.mode.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    }
                    HStack(spacing: 3) {
                        ForEach(Array(m.levels.enumerated()), id: \.offset) { _, v in
                            Capsule().fill(Color.white).frame(width: 3, height: 4 + v * 20)
                        }
                    }
                    .frame(height: 26)
                    .animation(.easeOut(duration: 0.08), value: m.levels)
                    if m.elapsedSeconds >= 3 {
                        Text(String(format: "%d:%02d", m.elapsedSeconds / 60, m.elapsedSeconds % 60))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    if m.handsFree {
                        Button(action: { m.onConfirm?() }) { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                            .buttonStyle(CircleButton(fill: Color.accentColor))
                    }
                case .processing:
                    ProgressView().controlSize(.small).colorScheme(.dark)
                    Text(m.mode == .ask ? "思考中" : (m.mode == .translate ? "翻译中" : "整理中"))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                case .message(let text, let isError):
                    Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .yellow : .green)
                    Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(2)
                }
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 96, minHeight: 40)
            .background(Capsule().fill(Color.black.opacity(0.88)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .fixedSize()
            }
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.14), value: m.liveText.isEmpty)
    }
}

private struct CircleButton: ButtonStyle {
    var fill: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.white).frame(width: 24, height: 24)
            .background(Circle().fill(fill)).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// 屏幕底部居中的悬浮条，不抢焦点
final class Overlay {
    let model = OverlayModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 132),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: PillView(m: model))
    }

    /// 随便问时由刘海岛接手显示；返回 true 表示已经处理
    var redirect: ((OverlayModel.State) -> Bool)?

    func show(_ requested: OverlayModel.State, autoHide: Double? = nil) {
        let state = redirect?(requested) == true ? .hidden : requested
        hideWork?.cancel()
        model.state = state
        if state == .hidden { panel.orderOut(nil); return }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + 36))
        }
        panel.orderFrontRegardless()
        if let t = autoHide {
            let w = DispatchWorkItem { [weak self] in self?.show(.hidden) }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
        }
    }
}

// MARK: - 随便问的回答卡片

private struct AnswerView: View {
    var question: String
    var answer: String
    var onInsert: () -> Void
    var onClose: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            ScrollView {
                Text(answer).font(.system(size: 14)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(copied ? "已复制" : "复制") { TextIO.copy(answer); copied = true }
                Button("插入到光标处", action: onInsert)
                Spacer()
                Button("关闭", action: onClose).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(minWidth: 380, minHeight: 160)
    }
}

final class AnswerCard {
    private var panel: NSPanel?

    func show(question: String, answer: String) {
        close()
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 280),
                        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
                        backing: .buffered, defer: false)
        p.title = "随便问"
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: AnswerView(question: question, answer: answer, onInsert: { [weak self] in
            self?.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { TextIO.insert(answer) }
        }, onClose: { [weak self] in self?.close() }))
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - 220, y: f.minY + 110))
        }
        p.orderFrontRegardless()
        panel = p
    }

    func close() { panel?.orderOut(nil); panel = nil }
}
