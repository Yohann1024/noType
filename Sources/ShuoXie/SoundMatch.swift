import Foundation

/// 在本机按读音挑词：只把和这句话读音相近的词交给 AI。
/// 词典里存几百个人名也不会拖慢整理、不会误改普通词，也不会每次都把整份名单发出去（macOS 和 iOS 共用）
enum SoundMatch {
    static func relevant(_ words: [DictWord], to text: String) -> [DictWord] {
        let t = syllables(text)
        return words.filter { w in
            // 有「常被听成」记录的和英文词数量少、读音难比，始终带上
            if !w.note.isEmpty || !isHan(w.word) { return true }
            return occurs(syllables(w.word), in: t)
        }
    }

    /// 文字里有读音像词典、写法却不同的地方，说明需要 AI 看一眼
    static func suspicious(_ words: [DictWord], in text: String) -> Bool {
        let t = syllables(text)
        return words.contains { isHan($0.word) && !text.contains($0.word) && occurs(syllables($0.word), in: t) }
    }

    private static func isHan(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    }

    private static var cache: [String: [String]] = [:]
    private static let lock = NSLock()

    static func syllables(_ s: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[s] { return c }
        let m = NSMutableString(string: s)
        CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
        let r = (m as String).lowercased().split { !$0.isLetter }.map { fuzzy(String($0)) }
        if cache.count > 3000 { cache.removeAll() }
        cache[s] = r
        return r
    }

    /// 抹平最常见的混淆：平翘舌、前后鼻音
    private static func fuzzy(_ s: String) -> String {
        var t = s
        for (a, b) in [("zh", "z"), ("ch", "c"), ("sh", "s")] where t.hasPrefix(a) { t = b + t.dropFirst(2) }
        if t.hasSuffix("ng"), !t.hasSuffix("ong") { t.removeLast() }
        return t
    }

    /// 两个音节是否容易听混：完全同音，或声母、韵母有一个相同
    static func near(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let x = split(a), y = split(b)
        return !x.1.isEmpty && !y.1.isEmpty && (x.0 == y.0 || x.1 == y.1)
    }

    private static func split(_ s: String) -> (String, String) {
        guard let i = s.firstIndex(where: { "aeiouv".contains($0) }) else { return (s, "") }
        return (String(s[..<i]), String(s[i...]))
    }

    /// 允许有一个字读音略偏（声母或韵母相同）；单字词必须完全同音
    private static func occurs(_ w: [String], in t: [String]) -> Bool {
        guard !w.isEmpty, t.count >= w.count else { return false }
        for i in 0...(t.count - w.count) {
            var off = 0
            for j in w.indices where t[i + j] != w[j] {
                let a = split(t[i + j]), b = split(w[j])
                off += (w.count > 1 && (a.0 == b.0 || a.1 == b.1)) ? 1 : 9
                if off > 1 { break }
            }
            if off <= 1 { return true }
        }
        return false
    }
}
