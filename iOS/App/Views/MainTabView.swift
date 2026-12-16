import SwiftUI

/// noType 极简品牌图标（直接读取打包的 logo.png）
struct BrandLogoView: View {
    var size: CGFloat = 28
    var cornerRadius: CGFloat = 7

    var body: some View {
        Group {
            if let path = Bundle.main.path(forResource: "logo", ofType: "png"),
               let uiImage = UIImage(contentsOfFile: path) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.primary
                    Image(systemName: "waveform")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(Color(.systemBackground))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct MainTabView: View {
    @EnvironmentObject var coordinator: DictationCoordinator
    @State private var selectedTab: Int = 0

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                HomeTab()
                    .tabItem {
                        Label("首页", systemImage: "waveform")
                    }
                    .tag(0)

                HistoryTab()
                    .tabItem {
                        Label("历史", systemImage: "clock")
                    }
                    .tag(1)

                MemoryTab()
                    .tabItem {
                        Label("记忆", systemImage: "sparkles")
                    }
                    .tag(2)

                SettingsTab()
                    .tabItem {
                        Label("设置", systemImage: "slider.horizontal.3")
                    }
                    .tag(3)
            }
            .tint(.primary)

            if let msg = coordinator.toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.green)
                    Text(msg)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: coordinator.toastMessage)
    }
}
