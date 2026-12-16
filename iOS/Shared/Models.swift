import Foundation

enum InputMode: String, Codable, CaseIterable, Identifiable {
    case dictate, ask, translate
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dictate: return "听写"
        case .ask: return "随便问"
        case .translate: return "翻译"
        }
    }
}

enum IOSASRBackend: String, Codable, CaseIterable, Identifiable {
    case appleOnDevice, cohereCloud
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appleOnDevice: return "iPhone 本地识别（免费离线）"
        case .cohereCloud: return "Cohere 云端 API"
        }
    }
}

enum DictationOutputMode: String, Codable, CaseIterable, Identifiable {
    case afterFinish, liveStreaming
    var id: String { rawValue }
    var title: String {
        switch self {
        case .afterFinish: return "整段整理"
        case .liveStreaming: return "边说边出字"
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
        case .casual: return "口语轻松自然，像朋友聊天，句末不加句号"
        case .balanced: return "自然得体、清晰通顺"
        case .formal: return "专业严谨、标点规范"
        case .concise: return "极简干练、直奔主题"
        }
    }
}

struct IOSSettings: Codable, Equatable {
    var asrBackend: IOSASRBackend = .appleOnDevice
    var cohereKey: String = ""
    var cohereModel: String = "cohere-transcribe-2.0-nano"

    var deepseekKey: String = ""
    var deepseekBase: String = "https://api.deepseek.com"
    var deepseekModel: String = "deepseek-flash"

    var language: String = "zh-CN"       // zh-CN / en-US / ja-JP / ko-KR
    var translateTarget: String = "英语"
    var outputMode: DictationOutputMode = .afterFinish

    var polish: Bool = true
    var autoFormat: Bool = true
    var autoLearnDict: Bool = true
    var autoLearnStyle: Bool = true
    var autoMemorySchedule: Bool = true
    var sounds: Bool = true
    var haptics: Bool = true
    var translateTargets: [String] = ["英语"]   // 键盘长按麦克风可选，最多 3 个
    // 职业与专业词（引导里可选填写，帮助识别行业术语）
    var occupation = ""
    var occupationTerms: [String] = []
    var occupationTermsFor = ""        // 词表对应的职业，和 occupation 不同说明要重新生成
    var onboardingDone = false
    var onboardingStep = 0             // 中途退出后从这一步继续

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = IOSSettings()
        asrBackend = (try? c.decode(IOSASRBackend.self, forKey: .asrBackend)) ?? d.asrBackend
        cohereKey = (try? c.decode(String.self, forKey: .cohereKey)) ?? d.cohereKey
        cohereModel = (try? c.decode(String.self, forKey: .cohereModel)) ?? d.cohereModel
        deepseekKey = (try? c.decode(String.self, forKey: .deepseekKey)) ?? d.deepseekKey
        deepseekBase = (try? c.decode(String.self, forKey: .deepseekBase)) ?? d.deepseekBase
        deepseekModel = (try? c.decode(String.self, forKey: .deepseekModel)) ?? d.deepseekModel
        language = (try? c.decode(String.self, forKey: .language)) ?? d.language
        translateTarget = (try? c.decode(String.self, forKey: .translateTarget)) ?? d.translateTarget
        outputMode = (try? c.decode(DictationOutputMode.self, forKey: .outputMode)) ?? d.outputMode
        polish = (try? c.decode(Bool.self, forKey: .polish)) ?? d.polish
        autoFormat = (try? c.decode(Bool.self, forKey: .autoFormat)) ?? d.autoFormat
        autoLearnDict = (try? c.decode(Bool.self, forKey: .autoLearnDict)) ?? d.autoLearnDict
        autoLearnStyle = (try? c.decode(Bool.self, forKey: .autoLearnStyle)) ?? d.autoLearnStyle
        autoMemorySchedule = (try? c.decode(Bool.self, forKey: .autoMemorySchedule)) ?? d.autoMemorySchedule
        sounds = (try? c.decode(Bool.self, forKey: .sounds)) ?? d.sounds
        haptics = (try? c.decode(Bool.self, forKey: .haptics)) ?? d.haptics
        translateTargets = (try? c.decode([String].self, forKey: .translateTargets)) ?? [translateTarget]
        occupation = (try? c.decode(String.self, forKey: .occupation)) ?? d.occupation
        occupationTerms = (try? c.decode([String].self, forKey: .occupationTerms)) ?? d.occupationTerms
        occupationTermsFor = (try? c.decode(String.self, forKey: .occupationTermsFor)) ?? d.occupationTermsFor
        onboardingDone = (try? c.decode(Bool.self, forKey: .onboardingDone)) ?? d.onboardingDone
        onboardingStep = (try? c.decode(Int.self, forKey: .onboardingStep)) ?? d.onboardingStep
    }
}

struct HistoryItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var mode: InputMode
    var raw: String
    var text: String
    var duration: Double
    var correctedText: String? = nil
    var learnedWords: [String]? = nil
}

struct DictWord: Codable, Identifiable, Equatable {
    var id = UUID()
    var word: String
    var note: String = ""
    var autoLearned: Bool = false
    var createdAt = Date()
}

struct VoiceSnippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var trigger: String
    var expansion: String
    var createdAt = Date()
}

struct StyleSample: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var before: String
    var after: String
    var signal: String = ""
}

struct StyleProfile: Codable, Equatable {
    var tone: TonePreset = .auto
    var globalRules: [String] = []
    var customGlobalRule: String = ""
    var samples: [StyleSample] = []
    var lastAnalyzedAt: Date? = nil
    var samplesSinceLastAnalysis: Int = 0
}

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

struct PersonalFact: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    var fact: String
    var category: String = "记忆"
}
