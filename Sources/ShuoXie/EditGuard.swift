import Foundation

/// 检查 AI 整理稿的每一处改动：读音对不上的换词、没来由的删减和添加，一律退回用户原话。
/// 宁可留下看得出来的错字，也不要一句通顺的假话。
enum EditGuard {
    struct Change { var from: String; var to: String }
    struct Result { var text: String; var reverted: [Change] }

    private struct Tok { var key: String; var syl: String; var range: Range<String.Index>; var han: Bool }

    private static let digits: [Character: Double] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
    private static let units: [Character: Double] = ["十": 10, "百": 100, "千": 1000, "万": 10000, "亿": 100000000]
    private static let light = Set("的地得了着过是就也都还又呢吗吧啊呀哦嗯呃额哎唉诶嘛啦么个这那它他她们把给去来要会能可以在有和跟与及并且而但所以因为如果话说样子里面上下中当时候然后后其实什一些自己进行对于为到从被让让已经很非常比较再才只直接我你您呵点种此则即等之")
    private static let fillers = ["就是说", "怎么说呢", "的话", "然后", "那个", "这个", "就是", "还有", "其实", "比如说", "对吧", "是吧", "什么的", "这样子", "这样的话", "你知道", "相当于", "第一", "第二", "第三", "第四", "第五", "首先", "其次", "最后", "另外"]
    private static let negative = Set("不没别未无非")
    private static let corrections = ["不对", "不是", "说错", "算了", "改成", "换成", "应该是", "我是说", "当我没说", "不要了", "哦不", "取消", "wait", "actually", "sorry"]

    static func check(raw: String, out: String, licensed: [String], seen: String = "") -> Result {
        let a = tokens(raw), b = tokens(out)
        guard !a.isEmpty, !b.isEmpty, a.count * b.count < 4_000_000 else { return Result(text: out, reverted: []) }
        let lic = licensed.map { $0.lowercased() }.filter { $0.count >= 2 }
        // 窗口里正显示着的英文名，AI 照着改的可以信
        let shown = Set(seen.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.filter { $0.count >= 3 }.map(String.init))
        var edits: [(Range<String.Index>, String)] = []
        var reverted: [Change] = []
        for h in hunks(a, b) {
            let ra = Array(a[h.a]), rb = Array(b[h.b])
            if allowed(ra, rb, h, a, b, raw, out, lic) { continue }
            if content(ra).contains(where: { !$0.han }), let w = content(rb).first(where: { !$0.han }), shown.contains(w.key) { continue }
            let from = ra.isEmpty ? "" : String(raw[ra.first!.range.lowerBound..<ra.last!.range.upperBound])
            let to = rb.isEmpty ? "" : String(out[rb.first!.range.lowerBound..<rb.last!.range.upperBound])
            reverted.append(Change(from: from, to: to))
            if let f = rb.first, let l = rb.last {
                // 「版本的 noType」退回成中文时，前面为英文留的空格也去掉
                var s = f.range.lowerBound
                if s > out.startIndex, !f.han, let c = from.unicodeScalars.first, c.value >= 0x4E00 { let p = out.index(before: s); if out[p] == " " { s = p } }
                edits.append((s..<l.range.upperBound, from))
            } else {
                // 被删掉的整句补回原来的位置，连同它前后的停顿
                let at = h.b.lowerBound > 0 ? b[h.b.lowerBound - 1].range.upperBound : out.startIndex
                let lead = ra.first!.range.lowerBound > raw.startIndex && ",，。.!！?？;；".contains(raw[raw.index(before: ra.first!.range.lowerBound)]) && at > out.startIndex ? "，" : ""
                let end = ra.last!.range.upperBound
                let tail = lead.isEmpty && end < raw.endIndex && ",，。.!！?？;；".contains(raw[end]) && (at == out.endIndex || !",，。.!！?？;；".contains(out[at])) ? "，" : ""
                edits.append((at..<at, lead + from + tail))
            }
        }
        var text = out
        for (r, s) in edits.reversed() { text.replaceSubrange(r, with: s) }
        return Result(text: text, reverted: reverted)
    }

    // MARK: 判断一处改动

    private static func allowed(_ ra: [Tok], _ rb: [Tok], _ h: (a: Range<Int>, b: Range<Int>), _ a: [Tok], _ b: [Tok], _ raw: String, _ out: String, _ lic: [String]) -> Bool {
        let from = ra.map(\.key).joined(), to = rb.map(\.key).joined()
        // 改口：附近有「不对」「算了」这类话，删和换都听 AI 的
        let near = a[max(0, h.a.lowerBound - 4)..<min(a.count, h.a.upperBound + 4)].map(\.key).joined()
        if corrections.contains(where: near.contains) { return true }

        let ca = content(ra), cb = content(rb)
        // 换上去的是词典、屏幕或常用词里有的词：放宽，但读音不能差太远
        if !rb.isEmpty, !ra.isEmpty {
            let wide = b[max(0, h.b.lowerBound - 3)..<min(b.count, h.b.upperBound + 3)].map(\.key).joined()
            let known = lic.contains { $0.contains(to) ? wide.contains($0) : to.contains($0) }
            // 「DD机」→「钉钉」：英文字母对上读音开头，且是用户自己的词
            if lic.contains(to), let x = ra.first, !x.han, let y = rb.first, x.syl.first == y.syl.first { return true }
            if similar(ra, rb, loose: known) || (!ca.isEmpty && !cb.isEmpty && similar(ca, cb, loose: known)) { return true }
        }
        // 数字必须和说的一致
        if ra.count <= 3, rb.count <= 3, ca.contains(where: { $0.key.hasPrefix("#") }), cb.contains(where: { $0.key.hasPrefix("#") }), !cb.filter({ $0.key.hasPrefix("#") }).allSatisfy({ t in a.contains { $0.key == t.key } }) { return false }

        let bWide = Set(b[max(0, h.b.lowerBound - 25)..<min(b.count, h.b.upperBound + 25)].map(\.key))
        let aWide = Set(a[max(0, h.a.lowerBound - 25)..<min(a.count, h.a.upperBound + 25)].map(\.key))
        let lost = ca.filter { !bWide.contains($0.key) }
        let added = cb.filter { !aWide.contains($0.key) }

        // 同一个位置硬换成读音不搭的词：退回。长段重新组织语句的不管，硬拼回去反而读不通
        if !lost.isEmpty, !added.isEmpty {
            let solid = !raw[ra.first!.range.lowerBound..<ra.last!.range.upperBound].contains { !$0.isLetter && !$0.isNumber && $0 != " " }
            return !(solid && ra.count <= 6 && rb.count <= 6)
        }
        // 整个分句凭空消失：补回来
        if rb.isEmpty, wholeClause(ra, raw) {
            let meta = ["第一", "第二", "第三", "第四", "问题", "需求", "你觉得", "好吧", "怎么说"]
            return lost.isEmpty || (lost.count < 2 && !lost.contains { negative.contains(Character(String($0.key.prefix(1)))) }) || meta.contains(where: from.contains)
        }
        return true
    }

    private static func wholeClause(_ t: [Tok], _ raw: String) -> Bool {
        guard let f = t.first, let l = t.last, t.count >= 3 else { return false }
        let p = ",，。.!！?？;；"
        let s = f.range.lowerBound == raw.startIndex || p.contains(raw[raw.index(before: f.range.lowerBound)])
        let e = l.range.upperBound == raw.endIndex || p.contains(raw[l.range.upperBound])
        return s && e
    }

    /// 去掉口头语和虚字后剩下的实在内容
    private static func content(_ t: [Tok]) -> [Tok] {
        var keep = [Bool](repeating: true, count: t.count)
        for f in fillers {
            let cs = f.map(String.init)
            guard t.count >= cs.count else { continue }
            for i in 0...(t.count - cs.count) where (0..<cs.count).allSatisfy({ t[i + $0].key == cs[$0] }) { for j in 0..<cs.count { keep[i + j] = false } }
        }
        return zip(t, keep).filter { $0.1 && $0.0.key != "#1" && !($0.0.key.count == 1 && light.contains($0.0.key.first!)) }.map(\.0)
    }

    private static func similar(_ a: [Tok], _ b: [Tok], loose: Bool) -> Bool {
        if a.allSatisfy(\.han), b.allSatisfy(\.han), a.count == b.count {
            var off = 0
            for (x, y) in zip(a, b) where x.syl != y.syl { off += SoundMatch.near(x.syl, y.syl) ? 1 : 3 }
            // 一两个字的词差一个音就可能是另一个词，只有认识的词才放行
            if off == 0 || (loose && off <= max(1, a.count / 2)) || (a.count >= 3 && off <= 1) { return true }
        }
        let x = a.map(\.syl).joined(), y = b.map(\.syl).joined()
        guard !x.isEmpty, !y.isEmpty, !x.hasPrefix("#"), !y.hasPrefix("#") else { return false }
        let s = 1 - Double(distance(Array(x), Array(y))) / Double(max(x.count, y.count))
        // 英文拼错一两个字母很常见：scale → skill
        let latin = !a.contains(where: \.han) && !b.contains(where: \.han) && x.first == y.first
        return s >= (loose || latin ? 0.4 : 0.7)
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var d = Array(0...b.count)
        for i in 1...a.count {
            var prev = d[0]; d[0] = i
            for j in 1...b.count { let t = d[j]; d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1)); prev = t }
        }
        return d[b.count]
    }

    // MARK: 对齐

    private static func hunks(_ a: [Tok], _ b: [Tok]) -> [(a: Range<Int>, b: Range<Int>)] {
        let n = a.count, m = b.count, w = m + 1
        var d = [Float](repeating: 0, count: (n + 1) * w)
        for i in 0...n { d[i * w] = Float(i) }
        for j in 0...m { d[j] = Float(j) }
        func sub(_ x: Tok, _ y: Tok) -> Float { x.key == y.key ? 0 : x.han && y.han ? (x.syl == y.syl ? 0.4 : SoundMatch.near(x.syl, y.syl) ? 1.2 : 1.7) : 1.5 }
        for i in 1...n { for j in 1...m { d[i * w + j] = min(d[(i - 1) * w + j] + 1, d[i * w + j - 1] + 1, d[(i - 1) * w + j - 1] + sub(a[i - 1], b[j - 1])) } }
        var i = n, j = m
        var out: [(a: Range<Int>, b: Range<Int>)] = []
        var ea = n, eb = m, open = false
        func close() { if open { out.append((i..<ea, j..<eb)); open = false } }
        while i > 0 || j > 0 {
            if i > 0, j > 0, a[i - 1].key == b[j - 1].key, abs(d[i * w + j] - d[(i - 1) * w + j - 1]) < 0.001 { close(); i -= 1; j -= 1; continue }
            if !open { open = true; ea = i; eb = j }
            if i > 0, j > 0, abs(d[i * w + j] - d[(i - 1) * w + j - 1] - sub(a[i - 1], b[j - 1])) < 0.001 { i -= 1; j -= 1 }
            else if i > 0, abs(d[i * w + j] - d[(i - 1) * w + j] - 1) < 0.001 { i -= 1 } else { j -= 1 }
        }
        close()
        return out.reversed()
    }

    // MARK: 切词

    private static func tokens(_ s: String) -> [Tok] {
        var out: [Tok] = []
        var i = s.startIndex
        var lineStart = true
        while i < s.endIndex {
            let c = s[i]
            if c == "\n" { lineStart = true; i = s.index(after: i); continue }
            // 列表序号是排版，不算内容
            if lineStart, c.isNumber, let r = s[i...].range(of: #"^\d{1,2}[.、．)]\s*"#, options: .regularExpression) { i = r.upperBound; lineStart = false; continue }
            if !c.isWhitespace { lineStart = false }
            if let (v, e) = number(s, i) { out.append(Tok(key: "#" + v, syl: "#" + v, range: i..<e, han: false)); i = e; continue }
            if c.isASCII, c.isLetter {
                var e = i
                while e < s.endIndex, s[e].isASCII, s[e].isLetter || s[e].isNumber { e = s.index(after: e) }
                let w = s[i..<e].lowercased()
                out.append(Tok(key: w, syl: w, range: i..<e, han: false)); i = e; continue
            }
            let e = s.index(after: i)
            if c.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) {
                out.append(Tok(key: String(c), syl: "", range: i..<e, han: true))
            }
            i = e
        }
        // 连着的汉字一起注音，多音字更准
        var k = 0
        while k < out.count {
            guard out[k].han else { k += 1; continue }
            var e = k
            while e < out.count, out[e].han { e += 1 }
            let y = SoundMatch.syllables(out[k..<e].map(\.key).joined())
            for j in k..<e { out[j].syl = y.count == e - k ? y[j - k] : (SoundMatch.syllables(out[j].key).first ?? out[j].key) }
            k = e
        }
        return out
    }

    /// 「十二月」和「12 月」、「零点零五」和「0.05」算同一个数
    private static func number(_ s: String, _ start: String.Index) -> (String, String.Index)? {
        var i = start
        var percent = false
        if s[i...].hasPrefix("百分之") { percent = true; i = s.index(i, offsetBy: 3); guard i < s.endIndex else { return nil } }
        guard s[i].isASCII && s[i].isNumber || digits[s[i]] != nil || s[i] == "十" else { return nil }
        var total = 0.0, part = 0.0, cur = 0.0, frac = 0.0, scale = 0.0, run = 0
        while i < s.endIndex {
            let c = s[i], next = s.index(after: i)
            let v = digits[c] ?? (c.isASCII && c.isNumber ? Double(String(c)) : nil)
            if let v {
                if scale > 0 { frac += v * scale; scale /= 10 } else { cur = run > 0 ? cur * 10 + v : v; run += 1 }
            } else if let u = units[c] {
                if u >= 10000 { total = (total + part + cur + frac) * u; part = 0; frac = 0; scale = 0 } else { part += (cur == 0 ? 1 : cur) * u }
                cur = 0; run = 0
            } else if c == "点" || c == ".", scale == 0, next < s.endIndex, digits[s[next]] != nil || (s[next].isASCII && s[next].isNumber) { scale = 0.1 }
            else if c == ",", run > 0, next < s.endIndex, s[next].isASCII, s[next].isNumber, s[s.index(before: i)].isASCII, s[next...].prefix(3).count == 3, s[next...].prefix(3).allSatisfy({ $0.isASCII && $0.isNumber }) {}
            else { break }
            i = next
        }
        if i < s.endIndex, s[i] == "%" { percent = true; i = s.index(after: i) }
        let v = total + part + cur + frac
        return (String(format: "%.6g", v) + (percent ? "%" : ""), i)
    }
}
