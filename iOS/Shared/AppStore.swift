import Foundation

/// App Group 共享状态仓库（主应用与键盘扩展共用一份历史、词典、配置与记忆）
final class AppStore: ObservableObject {
    static let shared = AppStore()

    private let dir: URL

    @Published var settings: IOSSettings { didSet { if settings != oldValue { save(settings, "settings.json") } } }
    @Published var history: [HistoryItem] { didSet { save(history, "history.json") } }
    @Published var dictionary: [DictWord] { didSet { save(dictionary, "dictionary.json") } }
    @Published var snippets: [VoiceSnippet] { didSet { save(snippets, "snippets.json") } }
    @Published var styleProfile: StyleProfile { didSet { if styleProfile != oldValue { save(styleProfile, "style_profile.json") } } }
    @Published var memoryActions: [MemoryAction] { didSet { save(memoryActions, "memory_actions.json") } }
    @Published var personalFacts: [PersonalFact] { didSet { save(personalFacts, "personal_facts.json") } }

    private init() {
        dir = SharedBridge.dataDir
        settings = Self.load("settings.json", dir) ?? IOSSettings()
        history = Self.load("history.json", dir) ?? []
        dictionary = Self.load("dictionary.json", dir) ?? []
        snippets = Self.load("snippets.json", dir) ?? []
        styleProfile = Self.load("style_profile.json", dir) ?? StyleProfile()
        memoryActions = Self.load("memory_actions.json", dir) ?? []
        personalFacts = Self.load("personal_facts.json", dir) ?? []
        // 升级上来的老用户不再走引导
        if !settings.onboardingDone, settings.onboardingStep == 0, !history.isEmpty || !settings.deepseekKey.isEmpty { settings.onboardingDone = true }
    }

    /// 键盘扩展切前台时从磁盘刷新最新历史和配置
    func reloadFromDisk() {
        if let s: IOSSettings = Self.load("settings.json", dir), s != settings { settings = s }
        if let h: [HistoryItem] = Self.load("history.json", dir), h != history { history = h }
        if let d: [DictWord] = Self.load("dictionary.json", dir), d != dictionary { dictionary = d }
        if let sn: [VoiceSnippet] = Self.load("snippets.json", dir), sn != snippets { snippets = sn }
    }

    private static func load<T: Decodable>(_ name: String, _ dir: URL) -> T? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(T.self, from: d)
    }

    private func save<T: Encodable>(_ v: T, _ name: String) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        guard let d = try? enc.encode(v) else { return }
        try? d.write(to: dir.appendingPathComponent(name), options: .atomic)
    }

    func addHistory(_ item: HistoryItem) {
        history.insert(item, at: 0)
        if history.count > 300 {
            history = Array(history.prefix(300))
        }
    }

    @discardableResult
    func upsertDictionaryWord(_ rawWord: String, note rawNote: String = "", autoLearned: Bool) -> Bool {
        let w = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, w.count <= 40 else { return false }
        let cleanNote = (n.caseInsensitiveCompare(w) == .orderedSame) ? "" : n
        if let idx = dictionary.firstIndex(where: { $0.word.caseInsensitiveCompare(w) == .orderedSame }) {
            guard !cleanNote.isEmpty else { return false }
            let existing = dictionary[idx].note
                .split(whereSeparator: { $0 == "/" || $0 == "、" || $0 == "," })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if existing.contains(where: { $0.caseInsensitiveCompare(cleanNote) == .orderedSame }) { return false }
            dictionary[idx].note = dictionary[idx].note.isEmpty ? cleanNote : "\(dictionary[idx].note) / \(cleanNote)"
            return true
        }
        dictionary.insert(DictWord(word: w, note: cleanNote, autoLearned: autoLearned), at: 0)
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

    func recordStyleSample(_ sample: StyleSample) {
        styleProfile.samples.insert(sample, at: 0)
        if styleProfile.samples.count > 60 {
            styleProfile.samples = Array(styleProfile.samples.prefix(60))
        }
        styleProfile.samplesSinceLastAnalysis += 1
    }
}
