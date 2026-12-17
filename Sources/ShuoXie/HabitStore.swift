import Foundation
import SQLite3

/// 用户的常用词表：从听写历史里数出来的，只有词和次数，存在本机
final class HabitStore {
    static let shared = HabitStore()
    private let lock = NSLock()
    private var imported: [String: Int] = [:]
    private var spoken: [String: Int] = [:]
    private var file: URL?

    var counts: [String: Int] {
        lock.lock(); defer { lock.unlock() }
        return imported.merging(spoken) { $0 + $1 }
    }

    func load(dir: URL, texts: [String]) {
        let f = dir.appendingPathComponent("habit_words.json")
        lock.lock(); file = f; lock.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            let old = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: f))) ?? [:]
            let now = HabitWords.count(texts)
            lock.lock(); imported = old; spoken = now; lock.unlock()
        }
    }

    func add(_ text: String) {
        DispatchQueue.global(qos: .utility).async { [self] in
            let n = HabitWords.count([text])
            lock.lock(); spoken.merge(n) { $0 + $1 }; lock.unlock()
        }
    }

    // MARK: 从 Typeless 学

    static let typelessDB = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Typeless/typeless.db")
    var canImport: Bool { FileManager.default.fileExists(atPath: Self.typelessDB.path) }
    var hasImported: Bool { lock.lock(); defer { lock.unlock() }; return !imported.isEmpty }

    /// 只读打开 Typeless 在本机的历史，数出常用词。不复制原文，不改动它的文件。返回学到的词数
    func importTypeless() -> Int {
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:" + Self.typelessDB.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)! + "?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { sqlite3_close(db); return 0 }
        defer { sqlite3_close(db) }
        var texts: [String] = []
        for table in ["history_v2", "history"] where texts.isEmpty {
            var st: OpaquePointer?
            if sqlite3_prepare_v2(db, "select refined_text from \(table) where mode='voice_transcript' and length(refined_text) between 2 and 3000", -1, &st, nil) == SQLITE_OK {
                while sqlite3_step(st) == SQLITE_ROW { if let c = sqlite3_column_text(st, 0) { texts.append(String(cString: c)) } }
            }
            sqlite3_finalize(st)
        }
        let n = HabitWords.count(texts).filter { $0.value >= 3 }
        guard !n.isEmpty else { return 0 }
        lock.lock(); imported = n; let f = file; lock.unlock()
        if let f, let d = try? JSONEncoder().encode(n) { try? d.write(to: f, options: .atomic) }
        return n.count
    }
}
