import SwiftUI

/// 学到的东西，给「学会了」提醒用
struct LearnedNotice: Equatable, Codable {
    var id = UUID()
    var word: String = ""      // 正确写法
    var wrong: String = ""     // 原来听成什么
    var more: Int = 0          // 同一次还学到几个
    var total: Int = 0         // 词典现在共多少词
    var habit: String = ""     // 学到的是文风习惯时用这个
}

/// 「学会了」动画：错词被划掉 → 换成对的词 → 光点散开 → 词数加一
/// macOS 悬浮条和 iOS 键盘、应用共用
struct LearnedCard: View {
    let notice: LearnedNotice
    var onUndo: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var struck = false
    @State private var swapped = false
    @State private var burst = false
    @State private var count = 0

    private let accent = LinearGradient(colors: [Color(red: 0.55, green: 0.80, blue: 1.0), Color(red: 0.72, green: 0.66, blue: 1.0)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ForEach(0..<8, id: \.self) { i in
                    let a = Double(i) / 8 * 2 * .pi
                    Circle().fill(accent).frame(width: i % 2 == 0 ? 4 : 2.5)
                        .offset(x: burst ? cos(a) * 21 : 0, y: burst ? sin(a) * 21 : 0)
                        .opacity(burst ? 0 : (swapped ? 1 : 0))
                }
                Image(systemName: "sparkles").font(.system(size: 18, weight: .semibold)).foregroundStyle(accent)
                    .scaleEffect(swapped ? 1 : 0.7).rotationEffect(.degrees(swapped ? 0 : -25))
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(notice.habit.isEmpty ? "学会了" : "记住了你的习惯").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                if notice.habit.isEmpty { wordLine } else {
                    Text(notice.habit).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
            }

            if notice.habit.isEmpty {
                VStack(spacing: 1) {
                    Text("\(count)").font(.system(size: 15, weight: .bold)).monospacedDigit().foregroundStyle(accent).contentTransition(.numericText(value: Double(count)))
                    Text("个词").font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
                }
                .padding(.leading, 4)
            }
            if let onUndo {
                Button("不用记", action: onUndo).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().fill(.white.opacity(0.14)))
            }
        }
        .padding(.leading, 14).padding(.trailing, onUndo == nil ? 18 : 12).padding(.vertical, 9)
        .background(Capsule().fill(Color(red: 0.07, green: 0.07, blue: 0.08)))
        .overlay(Capsule().strokeBorder(accent.opacity(swapped ? 0.55 : 0.15), lineWidth: 1))
        .fixedSize()
        .task(id: notice.id) { await play() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(notice.habit.isEmpty ? "学会了 \(notice.word)，词典共 \(notice.total) 个词" : "记住了你的习惯：\(notice.habit)")
    }

    private var wordLine: some View {
        ZStack(alignment: .leading) {
            if !notice.wrong.isEmpty && !swapped {
                Text(notice.wrong).foregroundStyle(.white.opacity(0.55))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in Capsule().fill(.white.opacity(0.8)).frame(width: struck ? g.size.width : 0, height: 1.5).position(x: (struck ? g.size.width : 0) / 2, y: g.size.height / 2) }
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if swapped || notice.wrong.isEmpty {
                Text(notice.more > 0 ? "\(notice.word) 等 \(notice.more + 1) 个词" : notice.word).foregroundStyle(.white)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .font(.system(size: 15, weight: .semibold)).lineLimit(1)
        .frame(minWidth: 56, alignment: .leading).clipped()
    }

    @MainActor private func play() async {
        struck = false; swapped = false; burst = false
        count = max(0, notice.total - notice.more - 1)
        if reduceMotion {
            swapped = true; burst = true; count = notice.total
            return
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        withAnimation(.easeInOut(duration: 0.28)) { struck = true }
        try? await Task.sleep(nanoseconds: 420_000_000)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.68)) { swapped = true }
        withAnimation(.easeOut(duration: 0.7)) { burst = true }
        try? await Task.sleep(nanoseconds: 180_000_000)
        withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { count = notice.total }
    }
}
