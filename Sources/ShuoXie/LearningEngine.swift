import Foundation

/// 轻量级中英文混排词级 Diff，用于在本地快速提取用户的局部替换词对（无需依赖云端 LLM 也能生效）。
enum WordDiff {
    struct Replacement: Equatable {
        let wrong: String
        let correct: String
    }

    /// 把字符串切成 token：连续英文/数字/连字符为 1 个词，每个中文字符或标点单独为 1 个 token
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var buf = ""
        func flush() {
            if !buf.isEmpty { tokens.append(buf); buf = "" }
        }
        for ch in text {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "'") {
                buf.append(ch)
            } else {
                flush()
                if !ch.isWhitespace {
                    tokens.append(String(ch))
                }
            }
        }
        flush()
        return tokens
    }

    private static func isPurePunctuation(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return trimmed.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
    }

    /// 用 LCS 提取局部词/短语替换对
    static func extractReplacements(from before: String, to after: String) -> [Replacement] {
        let a = tokenize(before)
        let b = tokenize(after)
        let n = a.count, m = b.count
        guard n > 0, m > 0, n <= 400, m <= 400 else { return [] }

        // 计算 LCS 动态规划表
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                if a[i] == b[j] {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }

        // 回溯提取未匹配段
        var i = 0, j = 0
        var removed: [String] = []
        var added: [String] = []
        var results: [Replacement] = []

        func flushChunk() {
            if !removed.isEmpty && !added.isEmpty {
                let wrong = joinTokens(removed)
                let right = joinTokens(added)
                if wrong != right,
                   !isPurePunctuation(wrong),
                   !isPurePunctuation(right),
                   wrong.count <= 20,
                   right.count <= 24,
                   removed.count <= 6,
                   added.count <= 6 {
                    results.append(Replacement(wrong: wrong, correct: right))
                }
            }
            removed.removeAll()
            added.removeAll()
        }

        while i < n && j < m {
            if a[i] == b[j] {
                flushChunk()
                i += 1; j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                removed.append(a[i]); i += 1
            } else {
                added.append(b[j]); j += 1
            }
        }
        while i < n { removed.append(a[i]); i += 1 }
        while j < m { added.append(b[j]); j += 1 }
        flushChunk()

        return results
    }

    private static func joinTokens(_ tokens: [String]) -> String {
        var out = ""
        for (idx, t) in tokens.enumerated() {
            if idx > 0 {
                let prev = tokens[idx - 1]
                let prevASCII = prev.last?.isASCII == true && (prev.last?.isLetter == true || prev.last?.isNumber == true)
                let curASCII = t.first?.isASCII == true && (t.first?.isLetter == true || t.first?.isNumber == true)
                if prevASCII && curASCII { out += " " }
            }
            out += t
        }
        return out
    }
}

/// 负责「纠正后自动加词典」与「个性化文风学习」的统一引擎
final class LearningEngine: ObservableObject {
    static let shared = LearningEngine()

    @Published var isAnalyzingStyle = false
    @Published var lastStatusMessage: String = ""

    /// 当后台自动学到词典词条时，回调给 Controller 弹底部轻量提示
    var onLearned: ((LearnedNotice) -> Void)?

    private var st: AppState { AppState.shared }

    private init() {}

    /// 处理一次用户纠正（来自粘贴后自动监听，或历史页手动点「纠正」）
    @MainActor
    func processCorrection(
        historyId: UUID?,
        app: String,
        raw: String,
        before: String,
        after: String,
        fromMonitor: Bool
    ) async {
        let beforeTrim = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let afterTrim = after.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !afterTrim.isEmpty, beforeTrim != afterTrim else { return }

        // 1. 更新历史记录中的已纠正文本
        if let hid = historyId, let idx = st.history.firstIndex(where: { $0.id == hid }) {
            st.history[idx].correctedText = afterTrim
        }

        let s = st.settings
        var dictEntries: [(word: String, note: String)] = []
        var styleSignal = ""

        // 2. 优先用 DeepSeek 语义区分「专有名词/错听词纠正」与「文风/表达偏好」；无 key 时退回本地 WordDiff
        if !s.deepseekKey.isEmpty {
            if let analyzed = await analyzeCorrectionWithLLM(app: app, raw: raw, before: beforeTrim, after: afterTrim, settings: s) {
                dictEntries = analyzed.dictEntries
                styleSignal = analyzed.styleSignal
            } else {
                dictEntries = WordDiff.extractReplacements(from: beforeTrim, to: afterTrim).map { ($0.correct, $0.wrong) }
            }
        } else {
            dictEntries = WordDiff.extractReplacements(from: beforeTrim, to: afterTrim).map { ($0.correct, $0.wrong) }
        }

        // 3. 自动加入词典
        var newlyAdded: [(word: String, note: String)] = []
        if s.autoLearnDict {
            for item in dictEntries {
                if st.upsertDictionaryWord(item.word, note: item.note, autoLearned: true) {
                    newlyAdded.append(item)
                }
            }
        }

        if !newlyAdded.isEmpty {
            let wordNames = newlyAdded.map(\.word)
            if let hid = historyId, let idx = st.history.firstIndex(where: { $0.id == hid }) {
                var existing = st.history[idx].learnedWords ?? []
                for w in wordNames where !existing.contains(w) { existing.append(w) }
                st.history[idx].learnedWords = existing
            }
            let toast: String
            if newlyAdded.count == 1, let first = newlyAdded.first {
                toast = first.note.isEmpty
                    ? "已自动加入词典：\(first.word)"
                    : "已自动加入词典：\(first.word) ← \(first.note)"
            } else {
                let summary = wordNames.prefix(3).joined(separator: "、")
                toast = wordNames.count > 3 ? "已自动加入词典：\(summary) 等 \(wordNames.count) 个词" : "已自动加入词典：\(summary)"
            }
            lastStatusMessage = toast
            if let first = newlyAdded.first {
                onLearned?(LearnedNotice(word: first.word, wrong: first.note, more: newlyAdded.count - 1, total: st.dictionary.count))
            }
        }

        // 4. 仅当这次修改确实包含文风/表达/标点变化（而非纯专有名词纠错）时，才记入文风学习样本
        let isPureDictFix = !dictEntries.isEmpty && styleSignal.isEmpty && WordDiff.extractReplacements(from: beforeTrim, to: afterTrim).count <= dictEntries.count
        if s.autoLearnStyle && !isPureDictFix {
            let sample = StyleSample(app: app, before: beforeTrim, after: afterTrim, signal: styleSignal)
            st.recordStyleSample(sample)
            if !styleSignal.isEmpty, newlyAdded.isEmpty, fromMonitor {
                onLearned?(LearnedNotice(habit: styleSignal))
            }
            // 至少累计 3 条真实文风修改样本后再自动提炼，避免单条样本过拟合
            if !s.deepseekKey.isEmpty && st.styleProfile.samples.count >= 3 && st.styleProfile.samplesSinceLastAnalysis >= 3 {
                Task { @MainActor in
                    await self.analyzeStyleNow(silent: true)
                }
            }
        }
    }

    private func analyzeCorrectionWithLLM(
        app: String,
        raw: String,
        before: String,
        after: String,
        settings s: Settings
    ) async -> (dictEntries: [(word: String, note: String)], styleSignal: String)? {
        let userPrompt = """
        应用：\(app.isEmpty ? "未知" : app)
        语音转写原话：\(raw.isEmpty ? before : raw)
        说写输出：\(before)
        用户修改后：\(after)
        """
        guard let reply = try? await DeepSeek.chat(
            system: Prompts.extractCorrection(),
            user: userPrompt,
            json: true,
            fast: true,
            settings: s
        ) else { return nil }

        guard let obj = Self.parseJSONObject(reply) else { return nil }
        var entries: [(String, String)] = []
        if let arr = obj["dictionary"] as? [[String: Any]] {
            for item in arr {
                let w = (item["word"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let n = (item["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !w.isEmpty && w.count <= 40 {
                    entries.append((w, n))
                }
            }
        }
        let signal = (obj["style_signal"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (entries, signal)
    }

    /// 主动或后台触发：综合用户的纠正样本与历史记录，提炼全局 + 分应用的个性化文风规则
    @MainActor
    func analyzeStyleNow(silent: Bool = false) async {
        let s = st.settings
        guard !s.deepseekKey.isEmpty else {
            if !silent { lastStatusMessage = "请先在「设置」里填写 DeepSeek API key" }
            return
        }
        guard !isAnalyzingStyle else { return }

        let samples = Array(st.styleProfile.samples.prefix(30))
        guard !samples.isEmpty else {
            if !silent { lastStatusMessage = "还没有足够的文风纠正记录可供分析（至少修改过 1 条表达偏好后可提炼）" }
            return
        }

        isAnalyzingStyle = true
        defer { isAnalyzingStyle = false }

        var parts: [String] = []
        let lines = samples.map { sm in
            let appLabel = sm.app.isEmpty ? "通用" : sm.app
            let sig = sm.signal.isEmpty ? "" : "（观察：\(sm.signal)）"
            return "- [\(appLabel)] 原输出：\(sm.before) → 用户改为：\(sm.after)\(sig)"
        }.joined(separator: "\n")
        parts.append("【用户手动纠正记录】\n\(lines)")
        if !st.styleProfile.globalRules.isEmpty {
            parts.append("【当前已学全局规则】\n" + st.styleProfile.globalRules.joined(separator: "\n"))
        }

        do {
            let reply = try await DeepSeek.chat(
                system: Prompts.synthesizeStyle(),
                user: parts.joined(separator: "\n\n"),
                json: true,
                settings: s
            )
            guard let obj = Self.parseJSONObject(reply) else {
                if !silent { lastStatusMessage = "文风分析结果格式异常" }
                return
            }

            if let globals = obj["global_rules"] as? [String] {
                st.styleProfile.globalRules = globals
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .prefix(8)
                    .map { $0 }
            }

            if let appsMap = obj["app_rules"] as? [String: [String]] {
                for (appName, rules) in appsMap {
                    let cleanName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanRules = rules
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .prefix(5)
                        .map { $0 }
                    guard !cleanName.isEmpty, !cleanRules.isEmpty else { continue }
                    st.ensureAppStyle(for: cleanName)
                    if let idx = st.styleProfile.appStyles.firstIndex(where: { $0.appName == cleanName }) {
                        st.styleProfile.appStyles[idx].learnedRules = cleanRules
                    }
                }
            }

            st.styleProfile.lastAnalyzedAt = Date()
            st.styleProfile.samplesSinceLastAnalysis = 0
            if !silent {
                lastStatusMessage = "文风提炼完成"
            }
        } catch {
            if !silent {
                lastStatusMessage = "文风分析失败：\(error.localizedDescription)"
            }
        }
    }

    private static func parseJSONObject(_ raw: String) -> [String: Any]? {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = body.firstIndex(of: "{"), let b = body.lastIndex(of: "}"), a < b {
            body = String(body[a...b])
        }
        return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
    }
}
