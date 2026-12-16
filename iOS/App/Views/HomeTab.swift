import SwiftUI

struct HomeTab: View {
    @EnvironmentObject var store: AppStore
    @EnvironmentObject var coordinator: DictationCoordinator
    @EnvironmentObject var memory: MemoryService

    private var chars: Int { store.history.reduce(0) { $0 + ($1.correctedText ?? $1.text).count } }
    private var spoken: Double { store.history.reduce(0) { $0 + $1.duration } / 60 }
    /// 手机打字按每分钟 40 字估算，减去实际说话时间
    private var saved: Int { max(0, Int((Double(chars) / 40 - spoken).rounded())) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            BrandLogoView(size: 26)
                            Text("noType").font(.system(size: 19, weight: .bold)).foregroundStyle(Theme.text)
                        }
                        .padding(.top, 12)
                        Text("按住说，\n松开就是字。").font(.system(size: 34, weight: .bold)).lineSpacing(2).foregroundStyle(Theme.text).padding(.top, 10)
                        statusRow
                        stats
                        growth
                        if let last = store.history.first { latest(last) }
                        if let act = store.memoryActions.first(where: { !$0.undone }) { memoryRow(act) }
                    }
                    .padding(.horizontal, 18).padding(.bottom, 20)
                }
                VoicePanel().padding(.bottom, 14)
            }
            .background(Theme.page).toolbar(.hidden, for: .navigationBar)
        }
    }

    @ViewBuilder private var statusRow: some View {
        if store.settings.deepseekKey.isEmpty {
            NavigationLink { AIServicePage() } label: { CardGroup { CardRow(icon: "key", title: "还差一步：填 AI 服务 key", subtitle: "填好后才会自动整理、翻译和代写") } }.buttonStyle(.plain)
        } else if !KeyboardStatus.enabled {
            NavigationLink { KeyboardGuidePage() } label: { CardGroup { CardRow(icon: "keyboard", title: "还没添加 noType 键盘", subtitle: "添加后在微信等应用里直接说话") } }.buttonStyle(.plain)
        } else if !coordinator.isKeyboardArmed {
            Button { coordinator.armForKeyboard() } label: { CardGroup { CardRow(icon: "mic", title: "麦克风已休息", subtitle: "点一下唤醒，再切回聊天就能直接说") } }.buttonStyle(.plain)
        }
    }

    private var stats: some View {
        CardGroup {
            HStack(spacing: 0) {
                stat("\(chars)", "说出的字")
                Rectangle().fill(Theme.line).frame(width: 1, height: 40)
                stat("\(store.history.count)", "次输入")
                Rectangle().fill(Theme.line).frame(width: 1, height: 40)
                stat("\(saved)", "省下的分钟")
            }.padding(.vertical, 16)
        }
    }

    /// 越用越懂你
    private var growth: some View {
        let learned = store.dictionary.filter(\.autoLearned)
        let parts = ["学会 \(learned.count) 个词",
                     store.settings.occupationTerms.isEmpty ? "" : "行业词 \(store.settings.occupationTerms.count) 个",
                     store.styleProfile.globalRules.isEmpty ? "" : "摸清 \(store.styleProfile.globalRules.count) 个习惯"].filter { !$0.isEmpty }
        return CardGroup {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text("越用越懂你").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                }
                Text(parts.joined(separator: " · ")).font(.system(size: 14)).foregroundStyle(Theme.sub)
                if learned.isEmpty {
                    Text("出字后直接改掉错字，下次它就会写对。").font(.system(size: 14)).foregroundStyle(Theme.sub)
                } else {
                    FlowLayout(spacing: 6) {
                        ForEach(learned.prefix(6)) { w in
                            HStack(spacing: 5) {
                                if !w.note.isEmpty { Text(w.note).strikethrough().foregroundStyle(Theme.faint) }
                                Text(w.word).fontWeight(.medium).foregroundStyle(Theme.text)
                            }.font(.system(size: 14)).lineLimit(1).padding(.horizontal, 11).frame(height: 30).background(Theme.fill, in: Capsule())
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 4) {
            Text(v).font(.system(size: 24, weight: .bold)).monospacedDigit().foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(l).font(.system(size: 13)).foregroundStyle(Theme.sub)
        }.frame(maxWidth: .infinity)
    }

    private func latest(_ item: HistoryItem) -> some View {
        let t = item.correctedText ?? item.text
        return CardGroup {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("最近一条").font(.system(size: 13)).foregroundStyle(Theme.sub)
                    Spacer()
                    Button { UIPasteboard.general.string = t; coordinator.showToast("已复制") } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 15)).foregroundStyle(Theme.text).frame(width: 36, height: 28)
                    }.buttonStyle(.plain).accessibilityLabel("复制")
                }
                Text(t).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(5).frame(maxWidth: .infinity, alignment: .leading)
            }.padding(16)
        }
    }

    private func memoryRow(_ act: MemoryAction) -> some View {
        CardGroup {
            HStack(spacing: 12) {
                Image(systemName: act.kind.icon).font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(act.title).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(1)
                    Text([act.kind.label, act.detail].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 13)).foregroundStyle(Theme.sub).lineLimit(1)
                }
                Spacer()
                if act.kind != .updatedEvent {
                    Button(act.kind == .cancelledEvent ? "恢复" : "撤销") { memory.undo(act) }.font(.system(size: 15)).foregroundStyle(Theme.link)
                }
            }.padding(16)
        }
    }
}

/// 应用内的说话区，和键盘同一套按钮（首页和引导的试说共用）
struct VoicePanel: View {
    @EnvironmentObject var coordinator: DictationCoordinator
    var modes = true

    var body: some View {
        VStack(spacing: 10) {
            switch coordinator.phase {
            case .idle:
                if modes {
                    HStack(spacing: 22) {
                        ForEach(InputMode.allCases) { m in
                            Button { coordinator.mode = m } label: {
                                Text(m.title).font(.system(size: 15, weight: coordinator.mode == m ? .semibold : .regular))
                                    .foregroundStyle(coordinator.mode == m ? Theme.text : Theme.faint).frame(height: 30)
                            }.buttonStyle(.plain).accessibilityAddTraits(coordinator.mode == m ? .isSelected : [])
                        }
                    }
                }
                Button { coordinator.start(mode: modes ? coordinator.mode : .dictate) } label: { MicPill() }.buttonStyle(.plain).accessibilityLabel("点按说话")
            case .recording:
                Text(coordinator.liveText.isEmpty ? "再次点按完成" : coordinator.liveText)
                    .font(.system(size: 15)).foregroundStyle(Theme.sub).lineLimit(3).truncationMode(.head).multilineTextAlignment(.center).padding(.horizontal, 30)
                ZStack {
                    Button { coordinator.finish() } label: { RecordingOrb(levels: coordinator.levels, size: 96) }.buttonStyle(.plain).accessibilityLabel("完成")
                    Button { coordinator.cancel() } label: {
                        Image(systemName: "xmark").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.text).frame(width: 44, height: 44).background(Theme.fill, in: Circle())
                    }.buttonStyle(.plain).offset(x: 112).accessibilityLabel("取消")
                }
            case .processing:
                ThinkingPill()
            }
        }
        .frame(maxWidth: .infinity).animation(.easeOut(duration: 0.18), value: coordinator.phase)
    }
}

enum KeyboardStatus {
    /// 系统设置里是否已添加 noType 键盘
    static var enabled: Bool {
        let mine = (Bundle.main.bundleIdentifier ?? "") + ".keyboard"
        return (UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String])?.contains(mine) ?? false
    }
    /// 键盘至少打开过一次并拿到了完全访问
    static var fullAccess: Bool { UserDefaults(suiteName: SharedBridge.appGroupID)?.bool(forKey: SharedBridge.fullAccessKey) ?? false }
}
