import AppKit
import SwiftUI
import CoreImage

@MainActor
final class IslandModel: ObservableObject {
    enum State: Equatable {
        case closed, listening(handsFree: Bool), thinking
        case answer(question: String, text: String)
        case note(String, ok: Bool)
        case music(Music.Card)
    }
    @Published var state = State.closed
    @Published var levels = [CGFloat](repeating: 0.08, count: 17)
    @Published var art: NSImage?
    @Published var tint = Color(red: 1, green: 0.5, blue: 0.62)
    @Published var copied = false
    /// 这块屏幕刘海的大小；没有刘海的屏幕高度是 0，从顶边长出来
    @Published var notch = CGSize(width: 185, height: 32)
    var shownAt = Date()
    var size = CGSize.zero

    func push(_ v: CGFloat) { levels.removeFirst(); levels.append(v) }
}

/// 顶边贴着屏幕、两侧带内弯小耳朵、底部圆角，看起来像刘海自己长大了
struct IslandShape: Shape {
    var ear: CGFloat
    var radius: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> { get { .init(ear, radius) } set { ear = newValue.first; radius = newValue.second } }

    func path(in r: CGRect) -> Path {
        let e = min(ear, r.height / 2), c = max(0, min(radius, r.height - e, (r.width - 2 * e) / 2))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + e, y: r.minY + e), control: CGPoint(x: r.minX + e, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + e, y: r.maxY - c))
        p.addQuadCurve(to: CGPoint(x: r.minX + e + c, y: r.maxY), control: CGPoint(x: r.minX + e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e - c, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - e, y: r.maxY - c), control: CGPoint(x: r.maxX - e, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - e, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - e, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @ObservedObject var m: IslandModel
    var actions: Island?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var width: CGFloat {
        let n = m.notch.width
        switch m.state {
        case .closed: return n
        case .listening(let free): return max(n + (free ? 150 : 90), 290)
        case .thinking: return max(n + 40, 230)
        case .answer: return 480
        case .note(let t, _): return min(440, max(n + 60, CGFloat(t.count) * 15 + 100))
        case .music: return 420
        }
    }
    private var open: Bool { m.state != .closed }
    private var shape: IslandShape { IslandShape(ear: open ? 9 : (m.notch.height > 0 ? 4 : 0), radius: open ? 24 : 10) }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: m.notch.height)
            content.transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)).animation(.easeOut(duration: 0.26).delay(0.10)), removal: .opacity.animation(.easeOut(duration: 0.08))))
        }
        .frame(width: width)
        .background {
            shape.fill(.black)
                .background { glow.opacity(glowing ? 1 : 0) }   // 一直在，才会跟着岛体一起长大
                .shadow(color: .black.opacity(open ? 0.35 : 0), radius: 14, y: 5)
        }
        .clipShape(Rectangle().inset(by: -60))
        .background(GeometryReader { g in Color.clear.onChange(of: g.size, initial: true) { _, s in m.size = s } })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.76), value: m.state)
        .environment(\.colorScheme, .dark)
    }

    private var glowing: Bool { switch m.state { case .listening, .thinking, .music: return true; default: return false } }
    private static let hues = [Color(hue: 0.56, saturation: 0.75, brightness: 1), Color(hue: 0.68, saturation: 0.65, brightness: 1), Color(hue: 0.82, saturation: 0.6, brightness: 1)]

    /// 贴着下沿的一圈流光，跟着声音呼吸
    private var glow: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !glowing)) { c in
            let t = c.date.timeIntervalSinceReferenceDate
            let loud: CGFloat = { if case .listening = m.state { return m.levels.suffix(4).max() ?? 0 }; return 0.35 + 0.25 * CGFloat(sin(t * 3)) }()
            let colors: [Color] = { if case .music = m.state { return [m.tint, m.tint.opacity(0.35), m.tint] }; return Self.hues + [Self.hues[0]] }()
            shape.stroke(AngularGradient(colors: colors, center: .center, angle: .radians(t * 1.1)), lineWidth: 3 + 5 * loud)
                .blur(radius: 6 + 7 * loud).opacity(0.45 + 0.5 * loud)
                .mask(Rectangle().padding(.top, m.notch.height).padding(-50).padding(.top, 50))
        }
    }

    @ViewBuilder private var content: some View {
        switch m.state {
        case .closed: EmptyView()
        case .listening(let free):
            HStack(spacing: 0) {
                if free { round("xmark", "取消") { actions?.onCancel?() } }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    ForEach(0..<17, id: \.self) { i in
                        Capsule().fill(Color(hue: 0.55 + Double(i) * 0.018, saturation: 0.6, brightness: 1))
                            .frame(width: 3.5, height: 4 + 26 * m.levels[i] * (1 - abs(CGFloat(i) - 8) * 0.055))
                    }
                }.frame(height: 32).animation(.easeOut(duration: 0.09), value: m.levels)
                Spacer(minLength: 0)
                if free { round("checkmark", "完成", filled: true) { actions?.onFinish?() } }
            }
            .padding(.horizontal, 26).padding(.top, 8).padding(.bottom, 14).accessibilityElement(children: .contain).accessibilityLabel("正在听")
        case .thinking:
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { c in
                let t = c.date.timeIntervalSinceReferenceDate
                HStack(spacing: 9) {
                    ForEach(0..<5, id: \.self) { i in
                        let k = max(0, sin(t * 5 - Double(i) * 0.75))
                        Circle().fill(Color(hue: 0.56 + Double(i) * 0.06, saturation: 0.6, brightness: 1)).frame(width: 7, height: 7).opacity(0.3 + 0.7 * k).scaleEffect(0.85 + 0.35 * k)
                    }
                }
            }
            .frame(height: 20).padding(.top, 8).padding(.bottom, 16).accessibilityLabel("正在想")
        case .answer(let q, let text):
            VStack(alignment: .leading, spacing: 9) {
                Text(q).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                if text.count > 260 || text.components(separatedBy: "\n").count > 9 {
                    ScrollView { reveal(text) }.frame(height: 230)
                } else { reveal(text) }
                HStack(spacing: 8) {
                    pill(m.copied ? "已复制" : "复制") { actions?.copy(text) }
                    pill("插入到光标处") { actions?.insert(text) }
                    Spacer()
                    round("xmark", "关闭") { actions?.close() }
                }.padding(.top, 3)
            }
            .padding(.horizontal, 28).padding(.top, 12).padding(.bottom, 16)
        case .note(let t, let ok):
            HStack(spacing: 8) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").font(.system(size: 14)).foregroundStyle(ok ? Color(hue: 0.4, saturation: 0.55, brightness: 0.95) : .orange)
                Text(t).font(.system(size: 13.5, weight: .medium)).foregroundStyle(.white).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24).padding(.top, 9).padding(.bottom, 15)
        case .music(let c):
            HStack(spacing: 13) {
                Group {
                    if let a = m.art { Image(nsImage: a).resizable().scaledToFill() } else { ZStack { m.tint.opacity(0.35); Image(systemName: "music.note").font(.system(size: 20)).foregroundStyle(.white) } }
                }
                .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(c.artist).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer(minLength: 4)
                if c.playing { equalizer }
                HStack(spacing: 2) {
                    media("backward.fill", "上一首") { actions?.media(.previousTrack) }
                    media(c.playing ? "pause.fill" : "play.fill", c.playing ? "暂停" : "播放") { actions?.media(c.playing ? .pauseMusic : .resumeMusic) }
                    media("forward.fill", "下一首") { actions?.media(.nextTrack) }
                }
            }
            .padding(.horizontal, 26).padding(.top, 10).padding(.bottom, 17)
        }
    }

    /// 文字从左到右亮起来。整段先占好位置，高度不会跳
    private func reveal(_ s: String) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { c in
            let n = reduceMotion ? s.count : Int(c.date.timeIntervalSince(m.shownAt) * max(60, Double(s.count) / 1.8)) - 8
            let cut = s.index(s.startIndex, offsetBy: max(0, min(n, s.count)))
            (Text(s[..<cut]).foregroundColor(.white) + Text(s[cut...]).foregroundColor(.clear))
                .font(.system(size: 14.5)).lineSpacing(4).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement().accessibilityLabel(s)
    }

    private var equalizer: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { c in
            let t = c.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule().fill(m.tint).frame(width: 3, height: 5 + 17 * abs(sin(t * (3.1 + Double(i) * 0.7) + Double(i))))
                }
            }.frame(width: 26, height: 24)
        }.accessibilityHidden(true)
    }

    private func round(_ icon: String, _ label: String, filled: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(.white).frame(width: 27, height: 27)
                .background(Circle().fill(filled ? Color(hue: 0.6, saturation: 0.7, brightness: 0.95) : .white.opacity(0.16)))
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
    private func media(_ icon: String, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 13)).foregroundStyle(.white).frame(width: 30, height: 30).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
    private func pill(_ t: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Text(t).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 13).frame(height: 28).background(Capsule().fill(.white.opacity(0.16))) }.buttonStyle(.plain)
    }
}

/// 刘海岛：平时不存在，随便问时从刘海长出来，说完缩回去
@MainActor
final class Island {
    let model = IslandModel()
    var onCancel: (() -> Void)?
    var onFinish: (() -> Void)?
    private(set) var panel: NSPanel?
    private var closing: DispatchWorkItem?
    private var mouseTimer: Timer?
    private var target: NSRunningApplication?
    private static let canvas = NSSize(width: 620, height: 420)

    /// 正停在「在听」或「在想」，还等着下一步
    var waiting: Bool { switch model.state { case .listening, .thinking: return true; default: return false } }

    func listen(handsFree: Bool) {
        if case .listening = model.state {} else { model.levels = [CGFloat](repeating: 0.08, count: 17) }
        show(.listening(handsFree: handsFree))
    }
    func think() { show(.thinking) }
    func note(_ t: String, ok: Bool) { show(.note(t, ok: ok), hold: ok ? 2.2 : 3.6 + Double(t.count) * 0.04) }
    func answer(question: String, _ text: String, target: NSRunningApplication?) {
        self.target = target
        model.copied = false
        model.shownAt = Date()
        show(.answer(question: question, text: text), hold: max(10, Double(text.count) * 0.18))
    }
    func music(_ c: Music.Card) {
        if case .music(let old) = model.state, old.art == c.art {} else { model.art = nil; loadArt(c.art) }
        show(.music(c), hold: 7)
    }

    func media(_ a: DeskAction) {
        Task {
            _ = await DesktopActions.run(a)
            if let c = await Music.card() { music(c) }
        }
    }
    func copy(_ t: String) { TextIO.copy(t); model.copied = true; arm(1.2) }
    func insert(_ t: String) { close(); TextIO.insert(t, targetApp: target) }

    private func loadArt(_ link: String) {
        guard let u = URL(string: link), u.scheme == "https" else { return }
        Task {
            guard let (d, _) = try? await URLSession.shared.data(from: u), let img = NSImage(data: d), case .music(let c) = model.state, c.art == link else { return }
            withAnimation(.easeOut(duration: 0.25)) { model.art = img; if let t = Self.vivid(d) { model.tint = t } }
        }
    }

    /// 取封面的主色，调亮一点当流光的颜色
    private static func vivid(_ d: Data) -> Color? {
        guard let ci = CIImage(data: d), let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)]), let o = f.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(o, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let c = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        return Color(hue: c.hueComponent, saturation: min(0.75, max(0.35, c.saturationComponent * 1.4)), brightness: 1)
    }

    private func show(_ s: IslandModel.State, hold: Double? = nil) {
        closing?.cancel()
        if panel?.isVisible != true {
            place()
            panel?.orderFrontRegardless()
            // 先以刘海的大小出现，下一帧再长大
            DispatchQueue.main.async { self.model.state = s }
        } else { model.state = s }
        watchMouse()
        if let hold { arm(hold) }
    }

    func closeSoon() { arm(0.25) }

    private func arm(_ seconds: Double) {
        closing?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.hovered, case .answer = self.model.state { self.arm(1.5); return }
            if self.hovered, case .music = self.model.state { self.arm(1.5); return }
            self.close()
        }
        closing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    func close() {
        closing?.cancel()
        model.state = .closed
        mouseTimer?.invalidate()
        mouseTimer = nil
        panel?.ignoresMouseEvents = true
        let w = DispatchWorkItem { [weak self] in if self?.model.state == .closed { self?.panel?.orderOut(nil) } }
        closing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    /// 窗口比岛大一圈。鼠标不在岛上时让点击穿过去，不挡下面的窗口
    private func watchMouse() {
        panel?.ignoresMouseEvents = !hovered
        guard mouseTimer == nil else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.panel else { return }
                let ignore = !self.hovered
                if p.ignoresMouseEvents != ignore { p.ignoresMouseEvents = ignore }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        mouseTimer = t
    }

    private var hovered: Bool {
        guard let f = panel?.frame else { return false }
        let s = model.size, m = NSEvent.mouseLocation
        return NSRect(x: f.midX - s.width / 2, y: f.maxY - s.height, width: s.width, height: s.height).contains(m)
    }

    private func place() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.canvas), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)   // 盖在菜单栏上面
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.hidesOnDeactivate = false
            p.isMovable = false
            let v = NSHostingView(rootView: IslandView(m: model, actions: self))
            v.safeAreaRegions = []   // 别给刘海让位置，就是要贴着它
            p.contentView = v
            panel = p
        }
        guard let s = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main else { return }
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, s.safeAreaInsets.top > 0 {
            model.notch = CGSize(width: r.minX - l.maxX, height: s.safeAreaInsets.top)
        } else { model.notch = CGSize(width: 130, height: 0) }
        panel?.setFrame(NSRect(x: s.frame.midX - Self.canvas.width / 2, y: s.frame.maxY - Self.canvas.height, width: Self.canvas.width, height: Self.canvas.height), display: true)
    }
}
