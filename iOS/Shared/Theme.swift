import SwiftUI

/// 两端共用的颜色与语音按钮（主应用和键盘长得一样）
enum Theme {
    private static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { t in
            let v = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                           blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let page = dyn(0xFDFDFD, 0x0E0E0F)
    static let card = dyn(0xFFFFFF, 0x1A1A1C)
    static let line = dyn(0xF0F0F1, 0x2A2A2D)
    static let fill = dyn(0xF4F4F5, 0x222225)
    static let text = dyn(0x141414, 0xF4F4F5)
    static let sub = dyn(0x77777B, 0x98989E)
    static let faint = dyn(0xABABB0, 0x66666C)
    static let link = dyn(0x2B62D9, 0x6E9BFF)
    static let ink = dyn(0x1C191A, 0xF4F4F5)      // 黑色主按钮
    static let onInk = dyn(0xFFFFFF, 0x141414)
    // 键盘
    static let key = dyn(0xFFFFFF, 0x6B6B70)
    static let keyDim = dyn(0xC3C6CB, 0x4D4D52)
}

/// 待机时的黑色胶囊麦克风
struct MicPill: View {
    var width: CGFloat = 146
    var height: CGFloat = 60
    var body: some View {
        Capsule().fill(Theme.ink)
            .frame(width: width, height: height)
            .overlay(Image(systemName: "mic.fill").font(.system(size: height * 0.45)).foregroundStyle(Theme.onInk))
    }
}

/// 录音中的圆形按钮：外圈随音量起伏
struct RecordingOrb: View {
    var levels: [CGFloat]
    var size: CGFloat = 112

    private var loud: CGFloat { min(1, max(0, (levels.max() ?? 0) - 0.1)) }

    var body: some View {
        let bars = Array(levels.suffix(7))
        ZStack {
            Circle().fill(Theme.text.opacity(0.09)).frame(width: size * (1.06 + 0.24 * loud))
            Circle().fill(Theme.ink).frame(width: size)
            HStack(spacing: size * 0.042) {
                ForEach(Array(bars.enumerated()), id: \.offset) { i, v in
                    // 中间高两边低
                    let shape = 1 - abs(CGFloat(i) - 3) * 0.17
                    Capsule().fill(Theme.onInk)
                        .frame(width: size * 0.036, height: max(size * 0.036, (v - 0.08) * size * 0.52 * shape))
                }
            }
        }
        .frame(width: size * 1.3, height: size * 1.3)
        .animation(.easeOut(duration: 0.14), value: levels)
    }
}

/// 「思考中」胶囊，带一层扫过的进度
struct ThinkingPill: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
            Capsule().fill(Theme.ink)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.onInk.opacity(0.22)).frame(width: 130 * t)
                }
                .overlay(Text("思考中").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.onInk.opacity(0.65)))
                .frame(width: 130, height: 58)
                .clipShape(Capsule())
        }
        .accessibilityLabel("思考中")
    }
}

// MARK: - 翻译扇面

struct TranslateFan: View {
    var targets: [String]
    var pick: Int?
    var width: CGFloat

    /// 手指在扇面上方才算选中语言，下方是取消区
    static func index(at p: CGPoint, width: CGFloat, count: Int) -> Int? {
        guard count > 0, p.y < 98 else { return nil }
        return min(count - 1, max(0, Int(p.x / (width / CGFloat(count)))))
    }

    var body: some View {
        let n = targets.count
        ZStack {
            Text(pick == nil ? "滑到语言上翻译" : "松手开始翻译").font(.system(size: 13)).foregroundStyle(Theme.text.opacity(0.75))
                .position(x: width / 2, y: 22)
            // 取消区：一个顶部弧形的大面
            Ellipse().fill(LinearGradient(colors: [Theme.text.opacity(pick == nil ? 0.28 : 0.08), .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.23)))
                .frame(width: width * 1.9, height: 420).position(x: width / 2, y: 320)
            Text(pick == nil ? "松手取消" : "取消").font(.system(size: 14)).foregroundStyle(Theme.text).position(x: width / 2, y: 142)
            ForEach(Array(targets.enumerated()), id: \.offset) { i, t in
                let off = CGFloat(i) - CGFloat(n - 1) / 2      // -1, 0, 1
                let on = pick == i
                Text(t).font(.system(size: 15, weight: on ? .medium : .regular)).lineLimit(2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8).padding(.horizontal, 10)
                    .foregroundStyle(on ? Theme.onInk : Theme.text)
                    .frame(width: n == 1 ? 220 : width / CGFloat(n) - 12, height: 56)
                    .background(on ? Theme.ink : Theme.keyDim, in: Capsule())
                    .rotationEffect(.degrees(Double(off) * 11))
                    .scaleEffect(on ? 1.05 : 1)
                    .position(x: width / 2 + off * width / CGFloat(n), y: 66 + abs(off) * 14)
            }
        }
        .frame(width: width, height: 212).clipped()
        .animation(.easeOut(duration: 0.12), value: pick)
    }
}
