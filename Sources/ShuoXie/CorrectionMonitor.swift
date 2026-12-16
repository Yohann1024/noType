import Foundation
import ApplicationServices

/// 粘贴后纠正监听器：
/// 当「说写」把文字插入到目标应用后，在接下来 60 秒内以 0.35s 间隔轻量监听输入框的文本变化，
/// 并在用户按下回车发送前（onSubmitKey）立即抢先抓取最终编辑结果。
/// 支持原生控件与 Electron / Chromium 富文本输入框（通过 TextIO.readTextValue 子节点回退）。
/// 一旦检测到用户删改了错别字并停顿 2.0 秒（或按回车发送 / 切走焦点 / 开始下一次听写），
/// 自动提取修改后的版本交给 LearningEngine，从中学习错听词条（自动加词典）与文风偏好。
final class CorrectionMonitor {
    static let shared = CorrectionMonitor()

    private struct Session {
        let historyId: UUID
        let app: String
        let raw: String
        let insertedText: String
        let element: AXUIElement
        let prefixAnchor: String
        let suffixAnchor: String
        let wasEmptyBox: Bool
        let baselineValue: String
        var lastSeenValue: String
        var lastEditAt: Date?
        let startedAt: Date
    }

    private var session: Session?
    private var pollTimer: Timer?
    private var attachWork: DispatchWorkItem?
    private let maxMonitorSeconds: TimeInterval = 60.0
    private let settleSeconds: TimeInterval = 2.0

    private init() {}

    /// 每次插入文字后调用。beforeSnapshot 可选（即使粘贴前读不到，粘贴后也会尝试读取当前焦点元素）。
    func trackInsertion(
        historyId: UUID,
        app: String,
        raw: String,
        insertedText: String,
        beforeSnapshot: FocusedTextSnapshot?
    ) {
        finalizeNow()
        let s = AppState.shared.settings
        guard s.autoLearnDict || s.autoLearnStyle else { return }
        let trimmed = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 1500 else { return }

        scheduleAttach(
            attempt: 0,
            delay: 0.55,
            historyId: historyId,
            app: app,
            raw: raw,
            insertedText: insertedText,
            before: beforeSnapshot
        )
    }

    private func scheduleAttach(
        attempt: Int,
        delay: TimeInterval,
        historyId: UUID,
        app: String,
        raw: String,
        insertedText: String,
        before: FocusedTextSnapshot?
    ) {
        attachWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let attached = self.attachSession(
                historyId: historyId,
                app: app.isEmpty ? (before?.appName ?? TextIO.frontAppName) : app,
                raw: raw,
                insertedText: insertedText,
                before: before
            )
            // 部分 Electron/Qt 控件粘贴后渲染略慢，若首次未读到，450ms 后重试一次
            if !attached && attempt == 0 {
                self.scheduleAttach(
                    attempt: 1,
                    delay: 0.45,
                    historyId: historyId,
                    app: app,
                    raw: raw,
                    insertedText: insertedText,
                    before: before
                )
            }
        }
        attachWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @discardableResult
    private func attachSession(
        historyId: UUID,
        app: String,
        raw: String,
        insertedText: String,
        before: FocusedTextSnapshot?
    ) -> Bool {
        // 优先用粘贴前记录的控件；若为空或读不到值，尝试重新获取当前聚焦控件
        let element: AXUIElement
        let afterVal: String
        if let b = before, let v = TextIO.readTextValue(b.element), !v.isEmpty {
            element = b.element
            afterVal = v
        } else if let nowSnap = TextIO.focusedTextSnapshot(), !nowSnap.value.isEmpty {
            element = nowSnap.element
            afterVal = nowSnap.value
        } else {
            return false
        }

        // 确认刚刚插入的文字确实落在了输入框里
        let range = findInsertedRange(in: afterVal, inserted: insertedText, before: before)
        guard let range else { return false }

        let prefixStart = afterVal.index(range.lowerBound, offsetBy: -min(24, afterVal.distance(from: afterVal.startIndex, to: range.lowerBound)))
        let suffixEnd = afterVal.index(range.upperBound, offsetBy: min(24, afterVal.distance(from: range.upperBound, to: afterVal.endIndex)))
        let prefix = String(afterVal[prefixStart..<range.lowerBound])
        let suffix = String(afterVal[range.upperBound..<suffixEnd])
        let wasEmpty = prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        session = Session(
            historyId: historyId,
            app: app,
            raw: raw,
            insertedText: insertedText,
            element: element,
            prefixAnchor: prefix,
            suffixAnchor: suffix,
            wasEmptyBox: wasEmpty,
            baselineValue: afterVal,
            lastSeenValue: afterVal,
            lastEditAt: nil,
            startedAt: Date()
        )

        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            self?.poll()
        }
        return true
    }

    private func findInsertedRange(in afterVal: String, inserted: String, before: FocusedTextSnapshot?) -> Range<String.Index>? {
        if let sel = before?.selectedRange, sel.location >= 0 {
            let utf16 = afterVal.utf16
            if sel.location <= utf16.count,
               let startUTF16 = utf16.index(utf16.startIndex, offsetBy: sel.location, limitedBy: utf16.endIndex),
               let startIdx = startUTF16.samePosition(in: afterVal),
               afterVal[startIdx...].hasPrefix(inserted),
               let endIdx = afterVal.index(startIdx, offsetBy: inserted.count, limitedBy: afterVal.endIndex) {
                return startIdx..<endIdx
            }
        }
        if let exact = afterVal.range(of: inserted, options: .backwards) {
            return exact
        }
        // 容错：有些富文本编辑器会把换行变成空格或裁掉首尾空白
        let trimmed = inserted.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let r = afterVal.range(of: trimmed, options: .backwards) {
            return r
        }
        return nil
    }

    /// 用户按下回车（发送消息）的瞬间调用：趁输入框还没被清空，先抓最后一眼并提交学习！
    func captureBeforeSubmit() {
        guard var cur = session else { return }
        if let val = TextIO.readTextValue(cur.element),
           !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if val != cur.lastSeenValue {
                cur.lastSeenValue = val
                cur.lastEditAt = Date()
                session = cur
            }
        }
        if cur.lastSeenValue != cur.baselineValue {
            finalizeNow()
        }
    }

    private func poll() {
        guard var cur = session else { stopTimer(); return }
        let now = Date()

        // 超时结束
        if now.timeIntervalSince(cur.startedAt) >= maxMonitorSeconds {
            finalizeNow()
            return
        }

        // 若目标控件已不可读（例如消息已发送或窗口已关闭），用最后一次观测到的值收尾
        guard let val = TextIO.readTextValue(cur.element) else {
            finalizeNow()
            return
        }

        // 若输入框被清空（例如微信/Antigravity 按回车发走了），用清空前观测到的最新编辑状态收尾
        if val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !cur.baselineValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 如果用户刚才正在把错词删掉准备重打（整框清空不到 2.5 秒），别急着收尾，等他打完新词！
            if cur.wasEmptyBox, let editAt = cur.lastEditAt, now.timeIntervalSince(editAt) < 3.5 {
                return
            }
            if cur.wasEmptyBox && cur.lastEditAt == nil {
                cur.lastEditAt = now
                session = cur
                return
            }
            finalizeNow()
            return
        }

        if val != cur.lastSeenValue {
            cur.lastSeenValue = val
            cur.lastEditAt = now
            session = cur
            return
        }

        // 焦点离开该输入框 → 立即收尾
        if !TextIO.isElementStillFocused(cur.element) {
            finalizeNow()
            return
        }

        // 已有修改且用户停顿超过 settleSeconds → 若不是拼音输入法未上屏的半截文本（如 c'lou），立即分析
        if let editAt = cur.lastEditAt, cur.lastSeenValue != cur.baselineValue, now.timeIntervalSince(editAt) >= settleSeconds {
            if let edited = extractEditedSpan(from: cur.lastSeenValue, session: cur),
               Self.containsUncommittedPinyin(before: cur.insertedText, after: edited) {
                return
            }
            finalizeNow()
        }
    }

    /// 检测中文拼音输入法（如微信输入法、系统拼音）未上屏的预编辑片段，典型特征为带分词撇号的半截拼音（如 c'lou、sh'uo）
    private static func containsUncommittedPinyin(before: String, after: String) -> Bool {
        let reps = WordDiff.extractReplacements(from: before, to: after)
        let pinyinPattern = #"[a-zA-Z]+'[a-zA-Z]+"#
        for r in reps {
            if r.correct.range(of: pinyinPattern, options: .regularExpression) != nil {
                let lower = r.correct.lowercased()
                let validSuffixes = ["'t", "'s", "'m", "'re", "'ve", "'ll", "'d"]
                let isEnglishContraction = validSuffixes.contains { lower.hasSuffix($0) }
                if !isEnglishContraction { return true }
            }
        }
        return false
    }

    /// 立即结束当前监听并提交检测到的纠正
    func finalizeNow() {
        attachWork?.cancel()
        attachWork = nil
        stopTimer()
        guard let cur = session else { return }
        session = nil

        guard cur.lastSeenValue != cur.baselineValue else { return }
        guard let edited = extractEditedSpan(from: cur.lastSeenValue, session: cur) else { return }

        let beforeTrim = cur.insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let afterTrim = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !afterTrim.isEmpty, beforeTrim != afterTrim else { return }
        // 若收尾时仍停留在拼音预编辑态（如 c'lou），放弃此次采样，不污染历史和词典
        if Self.containsUncommittedPinyin(before: beforeTrim, after: afterTrim) { return }

        // 忽略只是在末尾继续输入新句子的情况（没有改动原句本身）
        if afterTrim.hasPrefix(beforeTrim) {
            let tail = String(afterTrim.dropFirst(beforeTrim.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if tail.count > 2 { return }
        }

        // 长度剧烈变化（比如重写成完全不同的一大段）才跳过；短词整体删除重打允许通过
        let maxLen = max(beforeTrim.count * 2 + 40, 80)
        if afterTrim.count > maxLen { return }
        if beforeTrim.count >= 12 && afterTrim.count < max(2, beforeTrim.count / 5) { return }

        Task { @MainActor in
            await LearningEngine.shared.processCorrection(
                historyId: cur.historyId,
                app: cur.app,
                raw: cur.raw,
                before: beforeTrim,
                after: afterTrim,
                fromMonitor: true
            )
        }
    }

    private func extractEditedSpan(from fullText: String, session s: Session) -> String? {
        // 如果粘贴前输入框是空的，整框内容就是用户编辑后的结果（即便用户全删重打了正确词）
        if s.wasEmptyBox {
            return fullText
        }

        var start = fullText.startIndex
        var end = fullText.endIndex

        if !s.prefixAnchor.isEmpty {
            if let r = fullText.range(of: s.prefixAnchor) {
                start = r.upperBound
            } else {
                let shortPrefix = String(s.prefixAnchor.suffix(8))
                if shortPrefix.count >= 3, let r = fullText.range(of: shortPrefix) {
                    start = r.upperBound
                } else {
                    return nil
                }
            }
        }

        if !s.suffixAnchor.isEmpty {
            if let r = fullText.range(of: s.suffixAnchor, range: start..<fullText.endIndex) {
                end = r.lowerBound
            } else {
                let shortSuffix = String(s.suffixAnchor.prefix(8))
                if shortSuffix.count >= 3, let r = fullText.range(of: shortSuffix, range: start..<fullText.endIndex) {
                    end = r.lowerBound
                } else {
                    return nil
                }
            }
        }

        guard start <= end else { return nil }
        return String(fullText[start..<end])
    }

    private func stopTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }
}
