import Foundation
import NaturalLanguage

/// 从用户说过的话和当前窗口里找线索：哪些地方可能听错了、正确的词可能是什么。
/// 全部在本机按读音比对，只把挑出来的几个词交给 AI，不会把整屏文字发出去。
enum HabitWords {
    struct Hint: Equatable { var heard: String; var word: String }

    /// 词 → 出现次数。相邻的短词也拼起来算，「已付定金」「查看详情」这种说法才认得出
    static func count(_ texts: [String]) -> [String: Int] {
        var out: [String: Int] = [:]
        let tk = NLTokenizer(unit: .word)
        tk.setLanguage(.simplifiedChinese)
        for text in texts {
            tk.string = text
            var prev = ""
            var prevEnd = text.startIndex
            var seen = Set<String>()   // 一段话里说十遍也只算一次，避免被单次长文带偏
            tk.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
                let w = String(text[r])
                if isHan(w) {
                    if (2...6).contains(w.count) { seen.insert(w) }
                    if !prev.isEmpty, prevEnd == r.lowerBound, (2...5).contains(prev.count + w.count), !edge(prev.first!), !edge(w.last!) { seen.insert(prev + w) }
                    prev = w
                } else {
                    if w.count >= 2, w.count <= 20, w.unicodeScalars.allSatisfy({ $0.isASCII }), w.contains(where: \.isUppercase) { seen.insert(w) }
                    prev = ""
                }
                prevEnd = r.upperBound
                return true
            }
            for w in seen { out[w, default: 0] += 1 }
        }
        return out
    }

    /// 虚词打头或收尾的拼接没有意义
    private static func edge(_ c: Character) -> Bool { "的了是在和就也都还把被给我你他她它这那个有不没要会能去来吗呢吧啊呀一很太又再跟对让从到".contains(c) }

    static func isHan(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } }

    /// 原文里读音像常用词、写法却不同的地方
    static func hints(in raw: String, habits: [String: Int], words: [DictWord] = [], screen: String = "", limit: Int = 40) -> [Hint] {
        var freq = habits.filter { $0.value >= 3 }
        for w in words { freq[w.word, default: 0] += 12 }
        // 屏幕上正显示着的词最可信，出现一次就算数
        for (w, n) in count(screen.components(separatedBy: "\n")) { freq[w, default: 0] += 4 + n }
        var index: [String: [String]] = [:]
        for w in freq.keys where isHan(w) {
            let y = SoundMatch.syllables(w)
            guard y.count == w.count else { continue }
            index[y.joined(separator: " "), default: []].append(w)
            for i in y.indices { var k = y; k[i] = "*"; index[k.joined(separator: " "), default: []].append(w) }
        }
        var found: [(hint: Hint, score: Double)] = []
        for run in raw.split(whereSeparator: { !isHan(String($0)) }).map(String.init) {
            let cs = Array(run), ys = SoundMatch.syllables(run)
            guard ys.count == cs.count else { continue }
            // 词的边界：「是由」「的时」这种跨着两个词的片段不算
            var cut: Set<Int> = [0, cs.count]
            let tk = NLTokenizer(unit: .word)
            tk.setLanguage(.simplifiedChinese)
            tk.string = run
            tk.enumerateTokens(in: run.startIndex..<run.endIndex) { r, _ in
                cut.insert(run.distance(from: run.startIndex, to: r.lowerBound)); cut.insert(run.distance(from: run.startIndex, to: r.upperBound)); return true
            }
            for n in 2...6 where n <= cs.count {
                for i in 0...(cs.count - n) {
                    let whole = cut.contains(i) && cut.contains(i + n)
                    let solid = !edge(cs[i]) && !edge(cs[i + n - 1])
                    let heard = String(cs[i..<(i + n)]), y = Array(ys[i..<(i + n)])
                    let own = freq[heard] ?? 0
                    func add(_ w: String, _ exact: Bool) {
                        guard w != heard, !raw.contains(w), let f = freq[w] else { return }
                        // 原来的说法本身也常用，就别怀疑它
                        guard Double(f) >= Double(own) * (exact ? 1.5 : 5), exact || own <= 2 else { return }
                        found.append((Hint(heard: heard, word: w), Double(f) * (exact ? 4 : 1) * Double(n)))
                    }
                    for w in index[y.joined(separator: " ")] ?? [] where solid || n >= 3 { add(w, true) }
                    for j in 0..<n where whole && solid {
                        var k = y; k[j] = "*"
                        for w in index[k.joined(separator: " ")] ?? [] {
                            let z = SoundMatch.syllables(w)
                            if z[j] != y[j], SoundMatch.near(z[j], y[j]) { add(w, false) }
                        }
                    }
                }
            }
        }
        // 英文缩写少听一个字母：CM → CRM
        let terms = freq.filter { !isHan($0.key) }
        var pos = raw.startIndex
        while let r = raw.range(of: "[A-Za-z][A-Za-z0-9]+", options: .regularExpression, range: pos..<raw.endIndex) {
            pos = r.upperBound
            let heard = String(raw[r]), h = heard.lowercased()
            let own = terms.reduce(0) { $0 + ($1.key.lowercased() == h ? $1.value : 0) }
            for (w, f) in terms where w.lowercased() != h && Double(f) >= Double(own) * 4 && abs(w.count - heard.count) <= 2 {
                if EditGuard.distance(Array(h), Array(w.lowercased())) <= max(1, w.count / 3) { found.append((Hint(heard: heard, word: w), Double(f) * 8)) }
            }
        }
        // 用户纠正过的说法
        for w in words { for a in w.note.split(whereSeparator: { "/、,，".contains($0) }) {
            let a = a.trimmingCharacters(in: .whitespaces)
            if a.count >= 2, raw.contains(a), !raw.contains(w.word) { found.append((Hint(heard: a, word: w.word), 1e6)) }
        } }
        var out: [Hint] = []
        for f in found.sorted(by: { $0.score > $1.score }) where !out.contains(f.hint) {
            if out.filter({ $0.heard == f.hint.heard }).count < 4 { out.append(f.hint) }
            if out.count == limit { break }
        }
        return out
    }

    static func alike(_ a: String, _ b: String) -> Bool {
        guard a.count == b.count, isHan(a), isHan(b) else { return false }
        let x = SoundMatch.syllables(a), y = SoundMatch.syllables(b)
        return x.count == y.count && zip(x, y).allSatisfy { SoundMatch.near($0, $1) } && zip(x, y).contains { $0 == $1 }
    }

    private static func sounds(_ h: Hint) -> Bool { SoundMatch.syllables(h.heard) == SoundMatch.syllables(h.word) || !isHan(h.word) }

    /// 对着录音打过分之后：和原来一样像的直接换上，差一点的留给 AI 结合整句话判断，其余的丢掉
    static let sure = -2.6, maybe = -6.5

    static func settle(_ raw: String, _ hints: [Hint], _ scores: [Double], weight: [String: Int]) -> (text: String, unsure: [Hint]) {
        var text = raw
        var taken: [String] = [], unsure: [Hint] = []
        // 完全同音的优先，再考虑只是相近的
        let ranked = zip(hints, scores).sorted { $0.1 + (sounds($0.0) ? 3 : 0) > $1.1 + (sounds($1.0) ? 3 : 0) }
        for (h, s) in ranked {
            guard text.contains(h.heard), !taken.contains(where: { !Set($0).isDisjoint(with: Set(h.heard)) }) else { continue }
            let same = sounds(h)
            // 只有读音完全一样才直接换。读音只是相近的，分数再高也可能是另一个词（表情包、标签包），让 AI 看整句话定
            let pass = same && s >= sure
            // 几个候选咬得很紧，说明录音本身分不出来，交给 AI 看整句话
            let rival = ranked.contains { $0.0.heard == h.heard && $0.0.word != h.word && abs($0.1 - s) < 1 && (sounds($0.0) == same) }
            if pass, !rival {
                text = text.replacingOccurrences(of: h.heard, with: h.word)
                taken.append(h.heard)
            } else if s >= maybe, same || (s >= sure && (weight[h.word] ?? 0) >= 5) { unsure.append(h) }
        }
        return (text, unsure)
    }

    /// 用户常说的英文词和缩写，识别模型最容易听错
    static func latin(_ habits: [String: Int], limit: Int = 40) -> [String] {
        habits.filter { $0.value >= 3 && !isHan($0.key) }.sorted { $0.value > $1.value }.prefix(limit).map(\.key)
    }
}
