import Foundation
import SwiftUI

enum Mode: String, Codable, CaseIterable {
    case dictate, ask, translate
    var title: String {
        switch self {
        case .dictate: return "听写"
        case .ask: return "随便问"
        case .translate: return "翻译"
        }
    }
}

enum ASRBackend: String, Codable, CaseIterable {
    case local, cloud
    var title: String {
        switch self {
        case .local: return "本地部署（MLX）"
        case .cloud: return "云端（Cohere API）"
        }
    }
}

enum SoundStyle: String, Codable, CaseIterable {
    case crisp, system, morph
    var title: String {
        switch self {
        case .crisp: return "极简清脆（类 Typeless · 推荐）"
        case .system: return "系统清脆"
        case .morph: return "机械变形"
        }
    }
}

enum DictationOutputMode: String, Codable, CaseIterable {
    case afterFinish, liveStreaming
    var title: String {
        switch self {
        case .afterFinish: return "说完后整段整理"
        case .liveStreaming: return "边说边出字（实时）"
        }
    }
}

enum TonePreset: String, Codable, CaseIterable, Identifiable {
    case auto = "自动学习"
    case casual = "轻松口语"
    case balanced = "自然得体"
    case formal = "专业书面"
    case concise = "极简干练"
    var id: String { rawValue }

    var promptHint: String {
        switch self {
        case .auto: return ""
        case .casual: return "口语轻松自然，像朋友聊天，不生硬，句末通常不加句号"
        case .balanced: return "自然得体、清晰通顺，适度书面但不过于正式"
        case .formal: return "专业严谨、结构清晰、标点规范，适合正式沟通或文档"
        case .concise: return "极简干练、直奔主题、尽量压缩冗余表达和客套话"
        }
    }
}

/// 快捷键：修饰键位图 + 可选的普通键
struct Shortcut: Codable, Equatable {
    static let fn: UInt = 1, ctrl: UInt = 2, opt: UInt = 4, shift: UInt = 8, cmd: UInt = 16
    var mods: UInt
    var key: Int?

    var display: String {
        var s: [String] = []
        if mods & Shortcut.fn != 0 { s.append("Fn") }
        if mods & Shortcut.ctrl != 0 { s.append("⌃") }
        if mods & Shortcut.opt != 0 { s.append("⌥") }
        if mods & Shortcut.shift != 0 { s.append("⇧") }
        if mods & Shortcut.cmd != 0 { s.append("⌘") }
        if let k = key { s.append(Shortcut.keyName(k)) }
        return s.isEmpty ? "未设置" : s.joined(separator: " + ")
    }

    static func keyName(_ code: Int) -> String {
        let table: [Int: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
            12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
            22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
            32: "U", 33: "[", 34: "I", 35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K",
            41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space",
            50: "`", 51: "Delete", 96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9",
            103: "F11", 105: "F13", 106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
            118: "F4", 120: "F2", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return table[code] ?? "Key\(code)"
    }
}

struct Settings: Codable, Equatable {
    // 语音转写引擎（默认本地 Cohere Transcribe 2 Nano MLX）
    var asrBackend: ASRBackend = .local
    var localASRModel = "mlx-community/cohere-transcribe-2.0-nano-8bit"
    var localTranscriptMode = "clean"  // clean / verbatim
    var hfMirror = ""                  // 可选镜像，如 https://hf-mirror.com
    // 云端接口
    var cohereKey = ""
    var cohereModel = "cohere-transcribe-2.0"
    var deepseekKey = ""
    var deepseekBase = "https://api.deepseek.com"
    var deepseekModel = "deepseek-flash"
    // 快捷键（默认值与 Typeless 一致）
    var scDictate = Shortcut(mods: Shortcut.fn, key: nil)
    var scAsk = Shortcut(mods: Shortcut.fn, key: 49)
    var scTranslate = Shortcut(mods: Shortcut.fn | Shortcut.shift, key: nil)
    var scPasteLast = Shortcut(mods: Shortcut.ctrl | Shortcut.cmd, key: 9)
    // 语言
    var language = "zh"
    var translateTarget = "英语"
    // 音频
    var micUID = ""  // 空 = 跟随系统默认
    var sounds = true
    var soundStyle: SoundStyle = .crisp
    var muteBackground = true
    var voiceIsolation = false         // 实验性硬件 AUVP（外接/无线麦容易创建聚合设备卡顿，默认关闭；推荐用声纹过滤 + 系统语音突显）
    var voiceprintEnabled = false      // 本地声纹过滤（只识别我的声音，自动滤除旁人讲话）
    var voiceprintThreshold: Double = 0.45
    // 智能学习
    var autoLearnDict = true
    var autoLearnStyle = true
    var useContextAwareness = true  // 读取当前窗口标题与光标前后文，提升专名纠错与衔接
    var autoFormat = true           // Typeless 风格自动排版（多要点自动分点、长口述自动分段）
    var autoMemorySchedule = true   // 从说话内容中自动识别日程/提醒/取消行程，写入系统日历与提醒事项
    // 通用
    var dictationOutputMode: DictationOutputMode = .afterFinish
    var polish = true
    var launchAtLogin = false
    var showInDock = true
    var historyRetention: Double = -1  // 秒；-1 永久，0 不保存
    // 职业与专业词（引导里可选填写，帮助识别行业术语）
    var occupation = ""
    var occupationTerms: [String] = []
    var occupationTermsFor = ""        // 词表对应的职业，和 occupation 不同说明要重新生成
    var useIsland = true               // 随便问显示在刘海岛里
    var onboardingDone = false
    var onboardingStep = 0             // 中途退出后从这一步继续

    init() {}
    // 容错解码：新增字段时旧配置不会丢
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        asrBackend = (try? c.decode(ASRBackend.self, forKey: .asrBackend)) ?? d.asrBackend
        localASRModel = (try? c.decode(String.self, forKey: .localASRModel)) ?? d.localASRModel
        localTranscriptMode = (try? c.decode(String.self, forKey: .localTranscriptMode)) ?? d.localTranscriptMode
        hfMirror = (try? c.decode(String.self, forKey: .hfMirror)) ?? d.hfMirror
        cohereKey = (try? c.decode(String.self, forKey: .cohereKey)) ?? d.cohereKey
        cohereModel = (try? c.decode(String.self, forKey: .cohereModel)) ?? d.cohereModel
        deepseekKey = (try? c.decode(String.self, forKey: .deepseekKey)) ?? d.deepseekKey
        deepseekBase = (try? c.decode(String.self, forKey: .deepseekBase)) ?? d.deepseekBase
        deepseekModel = (try? c.decode(String.self, forKey: .deepseekModel)) ?? d.deepseekModel
        scDictate = (try? c.decode(Shortcut.self, forKey: .scDictate)) ?? d.scDictate
        scAsk = (try? c.decode(Shortcut.self, forKey: .scAsk)) ?? d.scAsk
        scTranslate = (try? c.decode(Shortcut.self, forKey: .scTranslate)) ?? d.scTranslate
        scPasteLast = (try? c.decode(Shortcut.self, forKey: .scPasteLast)) ?? d.scPasteLast
        language = (try? c.decode(String.self, forKey: .language)) ?? d.language
        translateTarget = (try? c.decode(String.self, forKey: .translateTarget)) ?? d.translateTarget
        micUID = (try? c.decode(String.self, forKey: .micUID)) ?? d.micUID
        sounds = (try? c.decode(Bool.self, forKey: .sounds)) ?? d.sounds
        soundStyle = (try? c.decode(SoundStyle.self, forKey: .soundStyle)) ?? d.soundStyle
        muteBackground = (try? c.decode(Bool.self, forKey: .muteBackground)) ?? d.muteBackground
        voiceIsolation = (try? c.decode(Bool.self, forKey: .voiceIsolation)) ?? d.voiceIsolation
        voiceprintEnabled = (try? c.decode(Bool.self, forKey: .voiceprintEnabled)) ?? d.voiceprintEnabled
        voiceprintThreshold = (try? c.decode(Double.self, forKey: .voiceprintThreshold)) ?? d.voiceprintThreshold
        autoLearnDict = (try? c.decode(Bool.self, forKey: .autoLearnDict)) ?? d.autoLearnDict
        autoLearnStyle = (try? c.decode(Bool.self, forKey: .autoLearnStyle)) ?? d.autoLearnStyle
        useContextAwareness = (try? c.decode(Bool.self, forKey: .useContextAwareness)) ?? d.useContextAwareness
        autoFormat = (try? c.decode(Bool.self, forKey: .autoFormat)) ?? d.autoFormat
        autoMemorySchedule = (try? c.decode(Bool.self, forKey: .autoMemorySchedule)) ?? d.autoMemorySchedule
        dictationOutputMode = (try? c.decode(DictationOutputMode.self, forKey: .dictationOutputMode)) ?? d.dictationOutputMode
        polish = (try? c.decode(Bool.self, forKey: .polish)) ?? d.polish
        launchAtLogin = (try? c.decode(Bool.self, forKey: .launchAtLogin)) ?? d.launchAtLogin
        showInDock = (try? c.decode(Bool.self, forKey: .showInDock)) ?? d.showInDock
        historyRetention = (try? c.decode(Double.self, forKey: .historyRetention)) ?? d.historyRetention
        occupation = (try? c.decode(String.self, forKey: .occupation)) ?? d.occupation
        occupationTerms = (try? c.decode([String].self, forKey: .occupationTerms)) ?? d.occupationTerms
        occupationTermsFor = (try? c.decode(String.self, forKey: .occupationTermsFor)) ?? d.occupationTermsFor
        useIsland = (try? c.decode(Bool.self, forKey: .useIsland)) ?? d.useIsland
        onboardingDone = (try? c.decode(Bool.self, forKey: .onboardingDone)) ?? d.onboardingDone
        onboardingStep = (try? c.decode(Int.self, forKey: .onboardingStep)) ?? d.onboardingStep
    }
}

struct HistoryItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var mode: Mode
    var raw: String               // 转写原文
    var text: String              // 最终输出
    var app: String
    var duration: Double
    var audioFile: String?        // Recordings 目录下的文件名
    var correctedText: String?    // 用户纠正后的文字
    var learnedWords: [String]?   // 从该条纠正里学到的词典词条

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        mode: Mode,
        raw: String,
        text: String,
        app: String,
        duration: Double,
        audioFile: String? = nil,
        correctedText: String? = nil,
        learnedWords: [String]? = nil
    ) {
        self.id = id
        self.date = date
        self.mode = mode
        self.raw = raw
        self.text = text
        self.app = app
        self.duration = duration
        self.audioFile = audioFile
        self.correctedText = correctedText
        self.learnedWords = learnedWords
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        date = (try? c.decode(Date.self, forKey: .date)) ?? Date()
        mode = (try? c.decode(Mode.self, forKey: .mode)) ?? .dictate
        raw = (try? c.decode(String.self, forKey: .raw)) ?? ""
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        app = (try? c.decode(String.self, forKey: .app)) ?? ""
        duration = (try? c.decode(Double.self, forKey: .duration)) ?? 0
        audioFile = try? c.decode(String.self, forKey: .audioFile)
        correctedText = try? c.decode(String.self, forKey: .correctedText)
        learnedWords = try? c.decode([String].self, forKey: .learnedWords)
    }
}

struct DictWord: Codable, Identifiable, Equatable {
    var id = UUID()
    var word: String
    var note: String = ""        // 可选：常被听错成什么
    var autoLearned: Bool = false
    var createdAt: Date = Date()

    init(id: UUID = UUID(), word: String, note: String = "", autoLearned: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.word = word
        self.note = note
        self.autoLearned = autoLearned
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        word = (try? c.decode(String.self, forKey: .word)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        autoLearned = (try? c.decode(Bool.self, forKey: .autoLearned)) ?? false
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
    }
}

/// 语音快捷短语（对标 Wispr Flow Snippets：说一句触发词，0ms 秒展成长文本/邮箱/地址/话术模板）
struct VoiceSnippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var trigger: String
    var expansion: String
    var createdAt: Date = Date()

    init(id: UUID = UUID(), trigger: String, expansion: String, createdAt: Date = Date()) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        trigger = (try? c.decode(String.self, forKey: .trigger)) ?? ""
        expansion = (try? c.decode(String.self, forKey: .expansion)) ?? ""
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
    }
}

struct AppStyleRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var appName: String
    var tone: TonePreset = .auto
    var learnedRules: [String] = []
    var customRule: String = ""
    var sampleCount: Int = 0
}

struct StyleSample: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var app: String
    var before: String
    var after: String
    var signal: String = ""
}

struct StyleProfile: Codable, Equatable {
    var globalRules: [String] = []
    var customGlobalRule: String = ""
    var appStyles: [AppStyleRule] = []
    var samples: [StyleSample] = []
    var lastAnalyzedAt: Date? = nil
    var samplesSinceLastAnalysis: Int = 0

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        globalRules = (try? c.decode([String].self, forKey: .globalRules)) ?? []
        customGlobalRule = (try? c.decode(String.self, forKey: .customGlobalRule)) ?? ""
        appStyles = (try? c.decode([AppStyleRule].self, forKey: .appStyles)) ?? []
        samples = (try? c.decode([StyleSample].self, forKey: .samples)) ?? []
        lastAnalyzedAt = try? c.decode(Date.self, forKey: .lastAnalyzedAt)
        samplesSinceLastAnalysis = (try? c.decode(Int.self, forKey: .samplesSinceLastAnalysis)) ?? 0
    }
}

/// 记忆与日程自动操作记录（写入日历、取消日历行程、更新日程、添加/完成提醒事项）
struct MemoryAction: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case createdEvent, updatedEvent, cancelledEvent, createdReminder, completedReminder
        var label: String {
            switch self {
            case .createdEvent: return "已写入日历"
            case .updatedEvent: return "已更新日程"
            case .cancelledEvent: return "已取消行程"
            case .createdReminder: return "已加提醒事项"
            case .completedReminder: return "已完成提醒"
            }
        }
        var icon: String {
            switch self {
            case .createdEvent: return "calendar.badge.plus"
            case .updatedEvent: return "calendar.badge.clock"
            case .cancelledEvent: return "calendar.badge.minus"
            case .createdReminder: return "checklist"
            case .completedReminder: return "checkmark.circle"
            }
        }
    }

    var id = UUID()
    var date = Date()
    var kind: Kind
    var title: String
    var detail: String = ""
    var sourceQuote: String = ""
    var eventIdentifier: String? = nil
    var startDate: Date? = nil
    var endDate: Date? = nil
    var isAllDay: Bool = false
    var location: String = ""
    var undone: Bool = false
    var reminderIdentifier: String? = nil   // 同时写进「提醒事项」的那一条
}

/// 长期个人记忆（「用的时间越长越了解我」：偏好、习惯、重要计划与人物背景）
struct PersonalFact: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var fact: String
    var category: String = "习惯"
}

final class AppState: ObservableObject {
    static let shared = AppState()

    let dir: URL
    let recordingsDir: URL
    let localVenvDir: URL
    let voiceprintURL: URL

    @Published var settings: Settings { didSet { if settings != oldValue { save(settings, "config.json", secret: true); onSettingsChanged?(oldValue) } } }
    @Published var history: [HistoryItem] { didSet { save(history, "history.json") } }
    @Published var dictionary: [DictWord] { didSet { save(dictionary, "dictionary.json") } }
    @Published var snippets: [VoiceSnippet] { didSet { save(snippets, "snippets.json") } }
    @Published var styleProfile: StyleProfile { didSet { if styleProfile != oldValue { save(styleProfile, "style_profile.json") } } }
    @Published var memoryActions: [MemoryAction] { didSet { save(memoryActions, "memory_actions.json") } }
    @Published var personalFacts: [PersonalFact] { didSet { save(personalFacts, "personal_facts.json") } }
    @Published var hasVoiceprint: Bool = false
    var onSettingsChanged: ((Settings) -> Void)?

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if let override = ProcessInfo.processInfo.environment["SHUOXIE_DATA"] {
            dir = URL(fileURLWithPath: override)
        } else {
            dir = base.appendingPathComponent("ShuoXie")
        }
        recordingsDir = dir.appendingPathComponent("Recordings")
        localVenvDir = dir.appendingPathComponent("local-asr-venv")
        voiceprintURL = dir.appendingPathComponent("voiceprint.json")
        try? FileManager.default.createDirectory(at: recordingsDir, withIntermediateDirectories: true)
        settings = AppState.load("config.json", dir) ?? Settings()
        history = AppState.load("history.json", dir) ?? []
        dictionary = AppState.load("dictionary.json", dir) ?? []
        snippets = AppState.load("snippets.json", dir) ?? []
        styleProfile = AppState.load("style_profile.json", dir) ?? StyleProfile()
        memoryActions = AppState.load("memory_actions.json", dir) ?? []
        personalFacts = AppState.load("personal_facts.json", dir) ?? []
        hasVoiceprint = FileManager.default.fileExists(atPath: voiceprintURL.path)
        // 升级上来的老用户不再走引导
        if !settings.onboardingDone, settings.onboardingStep == 0, !history.isEmpty || !settings.deepseekKey.isEmpty { settings.onboardingDone = true }
        pruneHistory()
        HabitStore.shared.load(dir: dir, texts: history.filter { $0.mode == .dictate }.map { $0.correctedText ?? $0.text })
    }

    func refreshVoiceprintStatus() {
        hasVoiceprint = FileManager.default.fileExists(atPath: voiceprintURL.path)
    }

    func deleteVoiceprint() {
        try? FileManager.default.removeItem(at: voiceprintURL)
        hasVoiceprint = false
        settings.voiceprintEnabled = false
    }

    private static func load<T: Decodable>(_ name: String, _ dir: URL) -> T? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(T.self, from: d)
    }

    private func save<T: Encodable>(_ v: T, _ name: String, secret: Bool = false) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        guard let d = try? enc.encode(v) else { return }
        let url = dir.appendingPathComponent(name)
        try? d.write(to: url, options: .atomic)
        if secret { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    func addHistory(_ item: HistoryItem) {
        if !item.app.isEmpty { ensureAppStyle(for: item.app) }
        guard settings.historyRetention != 0 else {
            if let f = item.audioFile { try? FileManager.default.removeItem(at: recordingsDir.appendingPathComponent(f)) }
            lastTranscript = item.text
            return
        }
        history.insert(item, at: 0)
        lastTranscript = item.text
        if item.mode == .dictate { HabitStore.shared.add(item.correctedText ?? item.text) }
    }

    /// 「粘贴上一条」用；不保存历史时也要能用，所以单独存一份在内存
    var lastTranscript: String = ""

    func deleteHistory(_ item: HistoryItem) {
        if let f = item.audioFile { try? FileManager.default.removeItem(at: recordingsDir.appendingPathComponent(f)) }
        history.removeAll { $0.id == item.id }
    }

    func deleteAllHistory() {
        for h in history { if let f = h.audioFile { try? FileManager.default.removeItem(at: recordingsDir.appendingPathComponent(f)) } }
        history = []
    }

    func pruneHistory() {
        let keep = settings.historyRetention
        guard keep > 0 else { return }
        let cutoff = Date().addingTimeInterval(-keep)
        for h in history where h.date < cutoff { deleteHistory(h) }
    }

    /// 添加或合并词典条目（返回是否新增或补充了错听备注）
    @discardableResult
    func upsertDictionaryWord(_ rawWord: String, note rawNote: String = "", autoLearned: Bool) -> Bool {
        let w = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, w.count <= 40 else { return false }
        let cleanNote = (n.caseInsensitiveCompare(w) == .orderedSame) ? "" : n
        if let idx = dictionary.firstIndex(where: { $0.word.caseInsensitiveCompare(w) == .orderedSame }) {
            // 若已有词条，但出现了新的错听形式，补充到 note 中
            guard !cleanNote.isEmpty else { return false }
            let existingNotes = dictionary[idx].note
                .split(whereSeparator: { $0 == "/" || $0 == "、" || $0 == "," })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if existingNotes.contains(where: { $0.caseInsensitiveCompare(cleanNote) == .orderedSame }) {
                return false
            }
            dictionary[idx].note = dictionary[idx].note.isEmpty ? cleanNote : "\(dictionary[idx].note) / \(cleanNote)"
            return true
        }
        dictionary.insert(DictWord(word: w, note: cleanNote, autoLearned: autoLearned, createdAt: Date()), at: 0)
        return true
    }

    @discardableResult
    func upsertSnippet(trigger rawTrigger: String, expansion rawExpansion: String) -> Bool {
        let t = rawTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = rawExpansion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !e.isEmpty else { return false }
        if let idx = snippets.firstIndex(where: { $0.trigger.caseInsensitiveCompare(t) == .orderedSame }) {
            snippets[idx].expansion = e
            return true
        }
        snippets.insert(VoiceSnippet(trigger: t, expansion: e), at: 0)
        return true
    }

    func ensureAppStyle(for appName: String) {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !styleProfile.appStyles.contains(where: { $0.appName == name }) {
            styleProfile.appStyles.append(AppStyleRule(appName: name))
        }
    }

    func recordStyleSample(_ sample: StyleSample) {
        styleProfile.samples.insert(sample, at: 0)
        if styleProfile.samples.count > 60 {
            styleProfile.samples = Array(styleProfile.samples.prefix(60))
        }
        styleProfile.samplesSinceLastAnalysis += 1
        if !sample.app.isEmpty {
            ensureAppStyle(for: sample.app)
            if let idx = styleProfile.appStyles.firstIndex(where: { $0.appName == sample.app }) {
                styleProfile.appStyles[idx].sampleCount += 1
            }
        }
    }
}
