import AppKit

/// 随便问里能替用户做的电脑操作。只有这份固定清单，AI 只能从中选，不能执行任意命令
enum DeskAction: Equatable {
    case playMusic(song: String, mood: String)
    case pauseMusic, resumeMusic, nextTrack, previousTrack, whatsPlaying
    case volumeBy(Int), volumeTo(Int), mute, unmute
    case openApp(String)
    case darkMode(Bool?)      // nil = 切换
    case lockScreen
    case unsupported(String)

    init?(json o: [String: Any]) {
        let s = { (k: String) in (o[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let n = (o["value"] as? NSNumber)?.intValue
        switch s("name") {
        case "play_music": self = .playMusic(song: s("song"), mood: s("mood"))
        case "pause_music": self = .pauseMusic
        case "resume_music": self = .resumeMusic
        case "next_track": self = .nextTrack
        case "previous_track": self = .previousTrack
        case "whats_playing": self = .whatsPlaying
        case "volume_change": self = .volumeBy(max(-100, min(100, n ?? 12)))
        case "volume_set": self = .volumeTo(max(0, min(100, n ?? 50)))
        case "mute": self = .mute
        case "unmute": self = .unmute
        case "open_app": guard !s("app").isEmpty else { return nil }; self = .openApp([s("app"), s("app_en")].filter { !$0.isEmpty }.joined(separator: "|"))
        case "dark_mode": self = .darkMode(o["on"] as? Bool)
        case "lock_screen": self = .lockScreen
        case "unsupported": self = .unsupported(s("what"))
        default: return nil
        }
    }

    /// 最常说的几句在本机直接认，不等 AI
    static func quick(_ raw: String) -> DeskAction? {
        var t = raw.lowercased().filter { !$0.isWhitespace && !"，。！？,.!?、~".contains($0) }
        for p in ["你好", "帮我", "请", "给我", "麻烦", "把", "嗯", "那个"] where t.hasPrefix(p) { t.removeFirst(p.count) }
        for p in ["一下", "吧", "呗", "啊", "谢谢", "点儿"] where t.hasSuffix(p) { t.removeLast(p.count); if p == "点儿" { t += "点" } }
        t = t.replacingOccurrences(of: "音量", with: "声音").replacingOccurrences(of: "调", with: "")
        switch t {
        case "来点音乐", "放点音乐", "放音乐", "播放音乐", "来首歌", "放首歌", "放歌", "听歌", "我想听歌", "我想听音乐": return .playMusic(song: "", mood: "")
        case "暂停", "暂停音乐", "暂停播放", "停止播放", "别放了", "音乐停", "停音乐", "关音乐", "音乐关", "关掉音乐", "音乐关掉": return .pauseMusic
        case "继续", "继续放", "继续播放", "接着放": return .resumeMusic
        case "下一首", "切歌", "换一首", "换首歌", "下一曲": return .nextTrack
        case "上一首", "上一曲": return .previousTrack
        case "这是什么歌", "这首歌叫什么", "现在放的什么歌", "这首是什么歌", "这什么歌": return .whatsPlaying
        case "声音小点", "声音小一点", "小点声", "小声点", "声音低点", "声音低一点", "声音太大了": return .volumeBy(-12)
        case "声音大点", "声音大一点", "大点声", "大声点", "声音高点", "声音高一点", "声音太小了": return .volumeBy(12)
        case "静音", "声音关", "关声音", "声音关掉", "关掉声音": return .mute
        case "取消静音", "打开声音", "声音打开", "解除静音": return .unmute
        case "锁屏", "锁屏幕", "锁定屏幕": return .lockScreen
        default: return nil
        }
    }

    /// 给 AI 判断用的说明
    static let prompt = """
    你是桌面助手的指令识别器。<voice> 是用户说的一句话（语音识别，可能有错字）。判断它是不是在让你操作电脑，输出一个 JSON 对象：
    - 是：{"actions":[{"name":...}]}，可以有多个，按顺序执行。name 只能是：
      play_music：放音乐。指定了歌、歌手或专辑就填 "song"（歌手加歌名，用常见写法，纠正识别错字）；只说了心情或场景就填 "mood"，从这些里选一个：热门、轻松、专注、安静、摇滚、爵士、嘻哈、睡觉、运动、开心；都没说就都留空
      pause_music、resume_music、next_track、previous_track、whats_playing
      volume_change："value" 为增减量，小一点 -12，小很多 -30，大一点 12，大很多 30
      volume_set："value" 为 0 到 100
      mute、unmute
      open_app：打开应用，"app" 填应用的中文名，"app_en" 填英文名（没有就不填）
      dark_mode：深色模式，"on" 为 true 或 false
      lock_screen：锁屏
      unsupported：明确要你操作这台电脑，但上面没有的事，"what" 用几个字写是什么事
    - 不是（提问、聊天、让你写东西、改文字、上网搜东西）：{"actions":[]}
    只输出 JSON。
    """
}

enum DesktopActions {
    /// 执行并返回要对用户说的话。做没做成按实际结果说
    @MainActor static func run(_ a: DeskAction) async -> (ok: Bool, text: String, dancing: Bool) {
        switch a {
        case .playMusic(let song, let mood): return await Music.play(song: song, mood: mood)
        case .pauseMusic:
            guard let p = Music.running else { return (true, "现在没在放音乐", false) }
            // 刚切歌时发的暂停会被吞掉，停住了才算数
            for _ in 0..<4 {
                guard await script(["tell application \"\(p.name)\" to pause"]) != nil else { return Music.denied(p) }
                try? await Task.sleep(nanoseconds: 250_000_000)
                if await Music.now(p)?.playing == false { return (true, "停了", false) }
            }
            return (false, "没停下来，再说一次试试", false)
        case .resumeMusic: return await Music.play(song: "", mood: "")
        case .nextTrack: return await Music.skip("next track")
        case .previousTrack: return await Music.skip("previous track")
        case .whatsPlaying:
            guard let p = Music.running, let now = await Music.now(p), now.playing else { return (true, "现在没在放音乐", false) }
            return (true, "这是\(now.title)", true)
        case .volumeBy(let d):
            return await setVolume("(output volume of (get volume settings)) + (\(d))")
        case .volumeTo(let v): return await setVolume("\(v)")
        case .mute: _ = await script(["set volume output muted true"]); return (true, "静音了", false)
        case .unmute: _ = await script(["set volume output muted false"]); return (true, "声音打开了", false)
        case .openApp(let name): return await openApp(name)
        case .darkMode(let on):
            let v = on.map { $0 ? "true" : "false" } ?? "not dark mode"
            let r = await script(["tell application \"System Events\" to tell appearance preferences", "set dark mode to \(v)", "return dark mode as text", "end tell"])
            return r == nil ? (false, "没切换成功。到「系统设置 › 隐私与安全性 › 自动化」里允许 noType 控制 System Events", false)
                : (true, r == "true" ? "切到深色了" : "切到浅色了", false)
        case .lockScreen:
            try? await Task.sleep(nanoseconds: 700_000_000)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["displaysleepnow"]
            return (try? p.run()) != nil ? (true, "屏幕关了", false) : (false, "没锁成", false)
        case .unsupported(let what): return (false, what.isEmpty ? "这个我还不会" : "\(what)，这个我还不会", false)
        }
    }

    /// 一次脚本里算好、设好、读回实际值
    private static func setVolume(_ expr: String) async -> (Bool, String, Bool) {
        let r = await script(["set t to \(expr)", "if t > 100 then set t to 100", "if t < 0 then set t to 0", "set volume output volume t",
                              "if t > 0 then set volume output muted false", "return output volume of (get volume settings)"])
        guard let now = r.flatMap(Int.init) else { return (false, "当前的音箱不支持用软件调音量", false) }
        return (true, now >= 100 ? "已经最大声了" : (now == 0 ? "已经没声了" : "音量 \(now)"), false)
    }

    @MainActor private static func openApp(_ names: String) async -> (Bool, String, Bool) {
        let fm = FileManager.default
        let name = names.components(separatedBy: "|")[0]
        let wants = names.components(separatedBy: "|").map { $0.lowercased().replacingOccurrences(of: " ", with: "") }.filter { !$0.isEmpty }
        var best: (url: URL, label: String, score: Int)?
        for dir in ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"] {
            for url in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "app" {
                let shown = ((NSMetadataItem(url: url)?.value(forAttribute: NSMetadataItemDisplayNameKey) as? String) ?? fm.displayName(atPath: url.path)).replacingOccurrences(of: ".app", with: "")
                let file = url.deletingPathExtension().lastPathComponent
                for n in [shown, file] { for want in wants {
                    let k = n.lowercased().replacingOccurrences(of: " ", with: "")
                    let score = k == want ? 3 : (k.hasPrefix(want) ? 2 : ((k.contains(want) || (want.contains(k) && k.count > 2)) ? 1 : 0))
                    if score > (best?.score ?? 0) { best = (url, shown, score) }
                } }
            }
        }
        guard let best else { return (false, "没找到「\(name)」这个应用", false) }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: best.url, configuration: .init())
            return (true, "\(best.label) 打开了", false)
        } catch { return (false, "\(best.label) 没打开：\(error.localizedDescription)", false) }
    }

    /// 在单独的进程里跑 AppleScript，不卡住键盘监听。传进来的内容都是固定写法，不拼用户说的话
    static func script(_ lines: [String]) async -> String? {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = lines.flatMap { ["-e", $0] }
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { c.resume(returning: nil); return }
                let d = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: p.terminationStatus == 0 ? (String(data: d, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : nil)
            }
        }
    }
}

/// 音乐：优先 Spotify，没装就用系统的「音乐」
enum Music {
    struct Player { let name: String, bundle: String }
    static let spotify = Player(name: "Spotify", bundle: "com.spotify.client")
    static let apple = Player(name: "Music", bundle: "com.apple.Music")

    static var preferred: Player { NSWorkspace.shared.urlForApplication(withBundleIdentifier: spotify.bundle) != nil ? spotify : apple }
    /// NSRunningApplication.runningApplications(withBundleIdentifier:) 偶尔会无故返回空，改从完整列表里找
    static func app(_ p: Player) -> NSRunningApplication? { NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == p.bundle && !$0.isTerminated } }
    static var running: Player? { [preferred, apple].first { app($0) != nil } }
    static func denied(_ p: Player) -> (Bool, String, Bool) {
        (false, "控制不了 \(p.name)。到「系统设置 › 隐私与安全性 › 自动化」里允许 noType 控制它", false)
    }

    /// Spotify 官方歌单
    private static let moods = ["热门": "37i9dQZF1DXcBWIGoYBM5M", "轻松": "37i9dQZF1DX0MLFaUdXnjA", "专注": "37i9dQZF1DWWQRwui0ExPn",
                                "安静": "37i9dQZF1DX4sWSpwq3LiO", "摇滚": "37i9dQZF1DWXRqgorJj26U", "爵士": "37i9dQZF1DX0SM0LYsmbMT",
                                "嘻哈": "37i9dQZF1DX0XUsuxWHRQd", "睡觉": "37i9dQZF1DWZd79rJ6a7lp", "运动": "37i9dQZF1DX76Wlfdnj7AP", "开心": "37i9dQZF1DXdPec7aLTmlC"]

    static func now(_ p: Player) async -> (playing: Bool, title: String, id: String)? {
        guard app(p) != nil, let r = await DesktopActions.script([
            "tell application \"\(p.name)\"", "set s to player state as text", "try", "set n to name of current track", "set a to artist of current track",
            p.name == "Spotify" ? "set i to id of current track" : "set i to (database ID of current track) as text",
            "on error", "set n to \"\"", "set a to \"\"", "set i to \"\"", "end try", "return s & linefeed & n & linefeed & a & linefeed & i", "end tell",
        ]) else { return nil }
        let l = r.components(separatedBy: .newlines) + ["", "", "", ""]
        return (l[0] == "playing", l[2].isEmpty ? "《\(l[1])》" : "\(l[2])的《\(l[1])》", l[3])
    }

    struct Card: Equatable { var title: String, artist: String, art: String, playing: Bool }
    /// 正在放的歌，给刘海岛显示
    static func card() async -> Card? {
        guard let p = running, let r = await DesktopActions.script([
            "tell application \"\(p.name)\"", "set n to name of current track", "set a to artist of current track", "set s to player state as text",
            p.name == "Spotify" ? "set u to artwork url of current track" : "set u to \"\"", "return n & linefeed & a & linefeed & s & linefeed & u", "end tell",
        ]) else { return nil }
        let l = r.components(separatedBy: .newlines) + ["", "", "", ""]
        return l[0].isEmpty ? nil : Card(title: l[0], artist: l[1], art: l[3], playing: l[2] == "playing")
    }

    @MainActor private static func launch(_ p: Player) async -> Bool {
        if app(p) != nil { return true }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.bundle) else { return false }
        let c = NSWorkspace.OpenConfiguration(); c.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: c)
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if app(p)?.isFinishedLaunching == true { try? await Task.sleep(nanoseconds: 3_500_000_000); return true }
        }
        return false
    }

    @MainActor static func play(song: String, mood: String) async -> (ok: Bool, text: String, dancing: Bool) {
        let p = preferred
        guard await launch(p) else { return (false, "\(p.name) 没打开", false) }
        guard let before = await now(p) else { return denied(p) }
        if !song.isEmpty {
            guard p.name == "Spotify" else {
                if let u = URL(string: "music://music.apple.com/search?term=" + (song.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")) { NSWorkspace.shared.open(u) }
                return (true, "在「音乐」里搜好了，点一下就能放", false)
            }
            // 正好在别的窗口里操作时会抢不到前台，再试一次
            var sent = await spotifyQuickPlay(song)
            if !sent { sent = await spotifyQuickPlay(song) }
            guard sent else { return (false, "没切到 Spotify，再说一次试试", false) }
        } else if p.name == "Spotify", let id = moods[mood] {
            _ = await DesktopActions.script(["tell application \"Spotify\" to play track \"spotify:playlist:\(id)\""])
        } else if before.playing, mood.isEmpty {
            return (true, "正在放\(before.title)", true)
        } else {
            _ = await DesktopActions.script(["tell application \"\(p.name)\" to play"])
        }
        var last = before
        for i in 0..<9 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if let n = await now(p) { last = n }
            // 点了歌要等真的换过去，免得报成上一首；本来就在放这首则多等一会再认
            if last.playing, last.title != "《》", song.isEmpty || last.id != before.id || i > 5 { return (true, "来了，\(last.title)", true) }
        }
        // 没有上次的播放记录：放热门歌单
        if p.name == "Spotify", song.isEmpty, mood.isEmpty { return await play(song: "", mood: "热门") }
        return (false, "没放起来，看一眼 \(p.name) 是不是要登录", false)
    }

    @MainActor static func skip(_ cmd: String) async -> (Bool, String, Bool) {
        guard let p = running else { return (true, "现在没在放音乐", false) }
        guard let before = await now(p) else { return denied(p) }
        _ = await DesktopActions.script(["tell application \"\(p.name)\" to \(cmd)"])
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if let n = await now(p), n.id != before.id { return (true, n.title, n.playing) }
        }
        return (true, "切了", before.playing)
    }

    /// 用 Spotify 自带的快速搜索（⌘K 输入，⇧回车播放最匹配的一条），放完切回原来的应用。
    /// 每次按键都直接发给 Spotify 进程，并确认它在最前面，不会打到别的窗口里
    @MainActor private static func spotifyQuickPlay(_ q: String) async -> Bool {
        guard let sp = app(spotify), let url = sp.bundleURL else { return false }
        let prev = NSWorkspace.shared.frontmostApplication
        defer { if let prev, prev.processIdentifier != sp.processIdentifier { prev.activate() } }
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        func front() -> Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == sp.processIdentifier }
        for _ in 0..<7 where !front() { try? await Task.sleep(nanoseconds: 120_000_000) }
        if !front() {
            _ = await DesktopActions.script(["tell application \"Spotify\" to activate"])
            for _ in 0..<8 where !front() { try? await Task.sleep(nanoseconds: 120_000_000) }
        }
        func press(_ key: CGKeyCode, _ flags: CGEventFlags = [], text: String? = nil) async -> Bool {
            guard front() else { return false }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return false }
                e.flags = flags
                if let text { let u = Array(text.utf16); e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
                e.setIntegerValueField(.eventSourceUserData, value: TextIO.syntheticEventTag)
                e.postToPid(sp.processIdentifier)
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            return true
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard await press(40, .maskCommand) else { return false }
        try? await Task.sleep(nanoseconds: 450_000_000)
        // 一次按键最多带约 20 个字符，长的分段发
        var rest = Substring(q.prefix(80))
        while !rest.isEmpty {
            guard await press(0, text: String(rest.prefix(16))) else { return false }
            rest = rest.dropFirst(16)
        }
        try? await Task.sleep(nanoseconds: 1_700_000_000)
        guard await press(36, .maskShift) else { return false }
        try? await Task.sleep(nanoseconds: 500_000_000)
        _ = await press(53)
        return true
    }
}
