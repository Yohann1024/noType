import SwiftUI

struct AccountTab: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PageTitle(title: "我的") { EmptyView() }
                ScrollView {
                    VStack(spacing: 22) {
                        CardGroup {
                            link(OccupationPage()) {
                                CardRow(icon: "briefcase", title: store.settings.occupation.isEmpty ? "你是做什么的？" : store.settings.occupation,
                                        subtitle: store.settings.occupation.isEmpty ? "填一下，专业词听得更准" : "行业词 \(store.settings.occupationTerms.count) 个")
                            }
                        }
                        CardGroup {
                            link(SettingsPage()) { CardRow(icon: "gearshape", title: "设置") }
                            CardLine()
                            link(StylePage()) { CardRow(icon: "signature", title: "我的文风") }
                            CardLine()
                            link(MemoryPage()) { CardRow(icon: "calendar", title: "日程与记忆") }
                        }
                        CardGroup {
                            Button { store.settings.onboardingStep = 0; store.settings.onboardingDone = false } label: { CardRow(icon: "book", title: "重新看一遍引导") }.buttonStyle(.plain)
                            CardLine()
                            Link(destination: URL(string: "https://github.com/Yohann1024/noType")!) { CardRow(icon: "chevron.left.forwardslash.chevron.right", title: "开源代码", trailing: "arrow.up.right") }
                        }
                        Text("noType \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.system(size: 13)).foregroundStyle(Theme.faint)
                    }.padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 30)
                }
            }
            .background(Theme.page).toolbar(.hidden, for: .navigationBar)
        }
    }

    private func link<D: View, L: View>(_ d: D, @ViewBuilder label: () -> L) -> some View {
        NavigationLink { d } label: { label() }.buttonStyle(.plain)
    }
}

struct OccupationPage: View {
    var body: some View {
        SubPage(title: "职业") {
            Text("只用来听准你这一行的专业词。填写的职业会发给你设置的 AI 服务。").font(.system(size: 14)).foregroundStyle(Theme.sub)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14)
            OccupationEditor()
        }
    }
}
