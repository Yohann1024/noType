import SwiftUI

/// noType 品牌图标（读取打包的 logo.png）
struct BrandLogoView: View {
    var size: CGFloat = 28
    var cornerRadius: CGFloat = 7
    var body: some View {
        Group {
            if let path = Bundle.main.path(forResource: "logo", ofType: "png"), let img = UIImage(contentsOfFile: path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Theme.ink.overlay(Image(systemName: "waveform").font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(Theme.onInk))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct MainTabView: View {
    @EnvironmentObject var coordinator: DictationCoordinator
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var learning: IOSLearningEngine
    @State private var tab = 0

    var body: some View {
        ZStack(alignment: .top) {
            if store.settings.onboardingDone {
                tabs
            } else {
                OnboardingView()
            }
            if let n = learning.notice {
                LearnedCard(notice: n).padding(.top, 8).transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: n.id) {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        if learning.notice?.id == n.id { learning.notice = nil }
                    }
            } else if let msg = coordinator.toastMessage {
                Text(msg).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.onInk).lineLimit(2)
                    .padding(.horizontal, 18).padding(.vertical, 12).background(Theme.ink, in: Capsule())
                    .padding(.horizontal, 24).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: coordinator.toastMessage)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: learning.notice)
        .sheet(isPresented: Binding(get: { coordinator.askAnswer != nil }, set: { if !$0 { coordinator.askAnswer = nil } })) {
            AnswerSheet(text: coordinator.askAnswer ?? "").presentationDetents([.medium, .large])
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            HomeTab().tabItem { Label("首页", systemImage: "house").environment(\.symbolVariants, tab == 0 ? .fill : .none) }.tag(0)
            HistoryTab().tabItem { Label("历史", systemImage: "clock").environment(\.symbolVariants, tab == 1 ? .fill : .none) }.tag(1)
            DictionaryTab().tabItem { Label("词典", systemImage: "book.closed").environment(\.symbolVariants, tab == 2 ? .fill : .none) }.tag(2)
            AccountTab().tabItem { Label("我的", systemImage: "person.crop.circle").environment(\.symbolVariants, tab == 3 ? .fill : .none) }.tag(3)
        }
        .tint(Theme.text)
    }
}

private struct AnswerSheet: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView { Text(text).font(.system(size: 17)).foregroundStyle(Theme.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            InkButton(title: "复制") { UIPasteboard.general.string = text; DictationCoordinator.shared.showToast("已复制") }
        }
        .padding(22).padding(.top, 10).background(Theme.page).presentationDragIndicator(.visible)
    }
}
