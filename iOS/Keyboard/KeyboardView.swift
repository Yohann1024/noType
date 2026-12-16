import SwiftUI

/// 语音键盘。布局：左上品牌、右上切换；中间麦克风；左右圆形小键；底部换行
struct KeyboardView: View {
    @ObservedObject var model: KeyboardBridgeModel

    enum Page { case voice, letters }
    @State private var page: Page = .voice
    @State private var startInSymbols = false
    @State private var fanOpen = false
    @State private var fanPick: Int?
    @State private var pressing = false
    @State private var holdTask: Task<Void, Never>?

    private var phase: SharedBridge.BridgeState.Phase { model.bridge.phase }
    private var busy: Bool { phase == .recording || phase == .processing }

    var body: some View {
        VStack(spacing: 0) {
            if !fanOpen { header.opacity(model.learned != nil && !busy ? 0 : 1) }
            if busy {
                busyStage
            } else if page == .letters {
                LettersView(model: model, symbols: startInSymbols)
            } else {
                idleStage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            if let n = model.learned, !busy, !fanOpen {
                LearnedCard(notice: n).padding(.top, 4).transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomLeading) {
            if model.needsInputModeSwitchKey && (page == .voice || busy) {
                Button { model.nextKeyboard() } label: {
                    Image(systemName: "globe").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.text)
                        .frame(width: 44, height: 40)
                }
                .buttonStyle(.plain).padding(.leading, 18).accessibilityLabel("下一个键盘")
            }
        }
    }

    // MARK: 顶栏

    private var header: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "waveform").font(.system(size: 14, weight: .bold))
                Text("noType").font(.system(size: 17, weight: .bold))
            }
            .foregroundStyle(Theme.text)
            Spacer()
            if busy {
                Button { model.tapCancel() } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text)
                        .frame(width: 42, height: 42).background(Theme.keyDim, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("取消")
            } else {
                HStack(spacing: 0) {
                    segment(active: page == .voice, label: "语音") { page = .voice } content: {
                        Image(systemName: "waveform").font(.system(size: 16, weight: .semibold))
                    }
                    segment(active: page == .letters, label: "英文键盘") { startInSymbols = false; page = .letters } content: {
                        Text("EN").font(.system(size: 14))
                    }
                }
                .padding(3).background(Theme.key, in: Capsule())
            }
        }
        .overlay {
            if busy && model.bridge.mode == InputMode.translate.rawValue {
                Text("翻译成\(model.bridge.target)").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.onInk)
                    .padding(.horizontal, 12).padding(.vertical, 5).background(Theme.ink, in: Capsule())
            }
        }
        .padding(.leading, 20).padding(.trailing, 18).padding(.top, 12)
        .frame(height: 56)
    }

    private func segment<C: View>(active: Bool, label: String, action: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        Button(action: action) {
            content().foregroundStyle(active ? Theme.text : Theme.sub)
                .frame(width: 50, height: 31)
                .background(active ? Theme.text.opacity(0.07) : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    // MARK: 待机

    private var idleStage: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                if fanOpen {
                    TranslateFan(targets: model.targets, pick: fanPick, width: w)
                } else {
                    Text(hint).font(.system(size: 13)).foregroundStyle(Theme.text.opacity(0.75))
                        .lineLimit(1).frame(width: w - 40).position(x: w / 2, y: 26)
                    sideButtons(width: w)
                }
                MicPill().opacity(fanOpen ? 0.001 : 1)
                    .scaleEffect(pressing && !fanOpen ? 0.96 : 1).animation(.easeOut(duration: 0.1), value: pressing)
                    .contentShape(Capsule())
                    .gesture(micGesture(width: w))
                    .position(x: w / 2, y: 76)
                    .accessibilityElement().accessibilityLabel("点按说话，长按翻译").accessibilityAddTraits(.isButton)
                    .accessibilityAction { tap() }
            }
            .coordinateSpace(name: "stage")
        }
    }

    private var hint: String {
        if !model.notice.isEmpty { return model.notice }
        return model.hasFullAccess ? "点按说话" : "先到「设置 › 键盘」允许完全访问"
    }

    private func tap() {
        guard model.hasFullAccess else { model.flash("还没允许完全访问，键盘用不了麦克风"); return }
        model.tapMic()
    }

    /// 轻点说话；按住弹出翻译扇面，滑到语言上松手开始，滑回下方松手取消。
    /// 只用一个手势自己计时：组合手势（长按接拖动再排除点按）在键盘里会把轻点吞掉
    private func micGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("stage"))
            .onChanged { v in
                if !pressing {
                    pressing = true
                    holdTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        guard !Task.isCancelled, pressing, model.hasFullAccess else { return }
                        model.haptic(.medium)
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { fanOpen = true }
                    }
                }
                guard fanOpen else { return }
                let pick = TranslateFan.index(at: v.location, width: width, count: model.targets.count)
                if pick != fanPick { fanPick = pick; model.haptic(.light) }
            }
            .onEnded { v in
                holdTask?.cancel()
                pressing = false
                if fanOpen {
                    if let i = fanPick, model.targets.indices.contains(i) { model.begin(.translate, target: model.targets[i]) }
                    withAnimation(.easeOut(duration: 0.15)) { fanOpen = false }
                    fanPick = nil
                } else if hypot(v.translation.width, v.translation.height) < 40 {
                    tap()
                }
            }
    }

    private func sideButtons(width w: CGFloat) -> some View {
        ZStack {
            if model.canUndo {
                RoundKey(icon: "arrow.uturn.backward", label: "撤销", fill: Theme.keyDim) { model.undo() }
                    .position(x: 44, y: 122)
            }
            if model.hasFullAccess {
                // 有选中的文字就是「说话修改」，没有就是「帮我写」
                RoundKey(icon: "wand.and.sparkles", label: model.selection.isEmpty ? "帮我写" : "说话修改", fill: Theme.key) { model.begin(.ask) }
                    .position(x: 44, y: 182)
            }
            Button { model.haptic(.light); model.insert("\n") } label: {
                Text(model.returnTitle).font(.system(size: 17)).foregroundStyle(Theme.text)
                    .frame(width: 116, height: 48).background(Theme.key, in: Capsule())
            }
            .buttonStyle(.plain).position(x: w / 2, y: 182)
            RepeatDeleteKey(model: model).position(x: w - 44, y: 122)
            RoundKey(text: "@", label: "符号键盘", fill: Theme.keyDim) { startInSymbols = true; page = .letters }
                .position(x: w - 44, y: 182)
        }
        .frame(width: w, height: 212)
    }

    // MARK: 录音与处理

    @ViewBuilder private var busyStage: some View {
        if phase == .processing {
            ThinkingPill().padding(.top, 42).frame(maxWidth: .infinity)
        } else if model.bridge.mode == InputMode.ask.rawValue {
            askStage
        } else {
            VStack(spacing: 0) {
                Button { model.tapMic() } label: { RecordingOrb(levels: model.waveLevels, size: 108) }
                    .buttonStyle(.plain).accessibilityLabel("完成")
                Text(model.bridge.liveText.isEmpty ? "再次点按完成" : model.bridge.liveText)
                    .font(.system(size: 13)).foregroundStyle(Theme.text.opacity(0.75))
                    .lineLimit(2).truncationMode(.head).multilineTextAlignment(.center)
                    .padding(.horizontal, 60).padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var askStage: some View {
        let sel = model.bridge.selection
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                Group {
                    if !model.bridge.liveText.isEmpty {
                        Text(model.bridge.liveText)
                    } else if !sel.isEmpty {
                        Text(sel).background(Theme.link.opacity(0.18))
                    } else {
                        Text("帮我写").foregroundStyle(Theme.sub)
                    }
                }
                .font(.system(size: 15)).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 108).padding(.horizontal, 22)
            HStack(spacing: 12) {
                Button { model.tapMic() } label: { RecordingOrb(levels: model.waveLevels, size: 46) }
                    .buttonStyle(.plain).accessibilityLabel("完成")
                VStack(alignment: .leading, spacing: 3) {
                    Text(sel.isEmpty ? "说说要写什么" : "说说怎么改").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("再次点按完成").font(.system(size: 13)).foregroundStyle(Theme.sub)
                }
            }
            .padding(.leading, 14)
        }
    }
}

// MARK: - 小键

private struct RoundKey: View {
    var icon: String?
    var text: String?
    var label: String
    var fill: Color
    var action: () -> Void

    init(icon: String? = nil, text: String? = nil, label: String, fill: Color, action: @escaping () -> Void) {
        self.icon = icon; self.text = text; self.label = label; self.fill = fill; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let icon { Image(systemName: icon).font(.system(size: 17)) } else { Text(text ?? "").font(.system(size: 19)) }
            }
            .foregroundStyle(Theme.text).frame(width: 47, height: 47).background(fill, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// 点一下删一个，按住连续删
private struct RepeatDeleteKey: View {
    @ObservedObject var model: KeyboardBridgeModel
    var circle = true
    @State private var timer: Timer?

    var body: some View {
        Image(systemName: "delete.left").font(.system(size: 18)).foregroundStyle(Theme.text)
            .frame(width: circle ? 47 : 44, height: circle ? 47 : 43)
            .background { if circle { Circle().fill(Theme.keyDim) } else { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.keyDim) } }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard timer == nil else { return }
                    model.haptic(.light)
                    model.deleteBackward()
                    let start = Date()
                    timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
                        guard Date().timeIntervalSince(start) > 0.4 else { return }
                        Task { @MainActor in model.deleteBackward() }
                    }
                }
                .onEnded { _ in timer?.invalidate(); timer = nil })
            .onDisappear { timer?.invalidate(); timer = nil }
            .accessibilityElement().accessibilityLabel("删除").accessibilityAddTraits(.isButton)
            .accessibilityAction { model.deleteBackward() }
    }
}

// MARK: - 英文与符号键盘

private struct LettersView: View {
    @ObservedObject var model: KeyboardBridgeModel
    enum Layer { case letters, numbers, symbols }
    @State private var layer: Layer
    @State private var shift = false
    @State private var caps = false
    @State private var lastShift = Date.distantPast

    init(model: KeyboardBridgeModel, symbols: Bool) {
        self.model = model
        _layer = State(initialValue: symbols ? .numbers : .letters)
    }

    private var rows: [[String]] {
        switch layer {
        case .letters: return ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { $0.map(String.init) }
        case .numbers: return ["1234567890", "-/：；（）¥@“”", "。，、？！."].map { $0.map(String.init) }
        case .symbols: return ["【】｛｝#%^*+=", "_—\\｜～《》$&·", "…，？！'"].map { $0.map(String.init) }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 6
            let unit = (geo.size.width - 8 - gap * 9) / 10
            VStack(spacing: 9) {
                ForEach(0..<2, id: \.self) { r in
                    HStack(spacing: gap) { ForEach(rows[r], id: \.self) { charKey($0, width: unit) } }
                }
                HStack(spacing: gap) {
                    leftKey.frame(width: unit * 1.3)
                    Spacer(minLength: 0)
                    ForEach(rows[2], id: \.self) { charKey($0, width: layer == .letters ? unit : unit * 1.2) }
                    Spacer(minLength: 0)
                    RepeatDeleteKey(model: model, circle: false)
                }
                HStack(spacing: gap) {
                    wideKey(layer == .letters ? "123" : "ABC", fill: Theme.keyDim, width: unit * 2) { layer = layer == .letters ? .numbers : .letters }
                    if model.needsInputModeSwitchKey {
                        Button { model.nextKeyboard() } label: {
                            Image(systemName: "globe").font(.system(size: 18)).foregroundStyle(Theme.text)
                                .frame(width: unit * 1.3, height: 43).background(Theme.keyDim, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }.buttonStyle(.plain).accessibilityLabel("下一个键盘")
                    }
                    wideKey("空格", fill: Theme.key, width: nil) { model.insert(" ") }
                    wideKey(model.returnTitle, fill: Theme.keyDim, width: unit * 2.4) { model.insert("\n") }
                }
            }
            .padding(.horizontal, 4).padding(.top, 5)
        }
    }

    private func charKey(_ c: String, width: CGFloat) -> some View {
        let out = layer == .letters && (shift || caps) ? c.uppercased() : c
        return Button {
            model.haptic(.light)
            model.insert(out)
            if !caps { shift = false }
        } label: {
            Text(out).font(.system(size: 22)).foregroundStyle(Theme.text)
                .frame(width: width, height: 43)
                .background(Theme.key, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 0, y: 1)
        }
        .buttonStyle(KeyPress())
    }

    @ViewBuilder private var leftKey: some View {
        if layer == .letters {
            Button {
                let now = Date()
                if caps { caps = false; shift = false }
                else if now.timeIntervalSince(lastShift) < 0.35 { caps = true }
                else { shift.toggle() }
                lastShift = now
            } label: {
                Image(systemName: caps ? "capslock.fill" : (shift ? "shift.fill" : "shift")).font(.system(size: 18)).foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity).frame(height: 43)
                    .background(shift || caps ? Theme.key : Theme.keyDim, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain).accessibilityLabel("大写")
        } else {
            wideKey(layer == .numbers ? "#+=" : "123", fill: Theme.keyDim, width: nil) { layer = layer == .numbers ? .symbols : .numbers }
        }
    }

    private func wideKey(_ t: String, fill: Color, width: CGFloat?, action: @escaping () -> Void) -> some View {
        Button { model.haptic(.light); action() } label: {
            Text(t).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: width ?? .infinity).frame(height: 43)
                .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct KeyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.overlay {
            if configuration.isPressed { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.text.opacity(0.18)) }
        }
    }
}
