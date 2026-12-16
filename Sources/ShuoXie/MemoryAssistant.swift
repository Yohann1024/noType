import Foundation
import EventKit

/// 智能记忆与日程助手（接入原生 macOS 日历 + 提醒事项）：
/// - 每次语音输入完成后在后台静默分析（0ms 额外听写延迟）
/// - 自动识别：新增日程（写入日历）、改期日程、**取消行程（从日历删除）**、新增/完成提醒事项、以及长期个人记忆
/// - 所有自动操作均记录在「记忆」页，支持一键撤销或恢复
final class MemoryAssistant: ObservableObject {
    static let shared = MemoryAssistant()

    private let store = EKEventStore()

    @Published var calendarAuthorized = false
    @Published var reminderAuthorized = false
    @Published var lastStatus: String = ""

    /// 后台写入/取消日程或提醒成功后，通知 Controller 弹底部轻量提示
    var onActionToast: ((String) -> Void)?

    private var st: AppState { AppState.shared }

    private init() {
        refreshPermissions()
    }

    func refreshPermissions() {
        let ev = EKEventStore.authorizationStatus(for: .event)
        let rem = EKEventStore.authorizationStatus(for: .reminder)
        DispatchQueue.main.async {
            self.calendarAuthorized = (ev == .fullAccess)
            self.reminderAuthorized = (rem == .fullAccess)
        }
    }

    @MainActor
    func requestCalendarAccess() async -> Bool {
        do {
            let ok = try await store.requestFullAccessToEvents()
            refreshPermissions()
            return ok
        } catch {
            refreshPermissions()
            return false
        }
    }

    @MainActor
    func requestReminderAccess() async -> Bool {
        do {
            let ok = try await store.requestFullAccessToReminders()
            refreshPermissions()
            return ok
        } catch {
            refreshPermissions()
            return false
        }
    }

    @MainActor
    func requestAllAccess() async {
        _ = await requestCalendarAccess()
        _ = await requestReminderAccess()
    }

    /// 快速本地预筛：过滤掉明显不可能含日程/提醒/取消/个人信息的超短寒暄，节省无谓调用
    private func mightContainActionableMemory(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 5 else { return false }
        let keywords = [
            "明天", "后天", "大后天", "今天", "今晚", "明早", "明晚", "下周", "这周", "本周", "周末", "下个月", "明年",
            "星期", "周一", "周二", "周三", "周四", "周五", "周六", "周日", "周天", "号", "点", "上午", "下午", "晚上",
            "提醒", "记得", "别忘", "忘了", "备忘", "待办", "安排", "计划", "行程", "约了", "见面", "开会", "吃饭", "去玩", "出发", "出差", "机票", "高铁",
            "取消", "不去了", "改期", "改成", "推迟", "提前", "算了", "不用", "已经买", "完成了", "办好了", "搞定了",
            "喜欢", "讨厌", "习惯", "过敏", "生日", "纪念日", "目标", "打算", "准备",
            "tomorrow", "today", "next week", "remind", "schedule", "meeting", "cancel", "reschedule", "todo", "don't forget"
        ]
        let lower = t.lowercased()
        return keywords.contains { lower.contains($0) }
    }

    /// 后台分析用户刚刚说的话（在主线程粘贴文字之后异步触发，绝不拖慢出字速度）
    func analyzeInBackground(raw: String, polished: String, app: String) {
        let s = st.settings
        guard s.autoMemorySchedule, !s.deepseekKey.isEmpty, s.onboardingDone else { return }  // 引导里试说的不写进日历
        let combined = polished.isEmpty ? raw : polished
        guard mightContainActionableMemory(combined) else { return }

        Task {
            await analyzeAndExecute(utterance: combined, app: app, settings: s)
        }
    }

    private func fetchUpcomingEvents() -> [EKEvent] {
        let status = EKEventStore.authorizationStatus(for: .event)
        guard status == .fullAccess else { return [] }
        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now
        let end = Calendar.current.date(byAdding: .day, value: 45, to: now) ?? now
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: pred).sorted { $0.startDate < $1.startDate }
    }

    private func fetchIncompleteReminders() async -> [EKReminder] {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        guard status == .fullAccess else { return [] }
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { cont in
            store.fetchReminders(matching: pred) { list in
                cont.resume(returning: list ?? [])
            }
        }
    }

    private func analyzeAndExecute(utterance: String, app: String, settings s: Settings) async {
        refreshPermissions()
        let events = fetchUpcomingEvents()
        let linked = await MainActor.run { Set(st.memoryActions.compactMap(\.reminderIdentifier)) }
        // 已和日程绑在一起的提醒跟着日程走，不单独列给 AI，免得一件事处理两次
        let reminders = await fetchIncompleteReminders().filter { !linked.contains($0.calendarItemIdentifier) }

        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy-MM-dd HH:mm EEEE"
        let nowStr = df.string(from: Date())

        let isoOut = DateFormatter()
        isoOut.dateFormat = "yyyy-MM-dd HH:mm"

        let eventsDesc: String
        if events.isEmpty {
            eventsDesc = "（无近期日历日程）"
        } else {
            eventsDesc = events.prefix(25).map { ev in
                let id = ev.eventIdentifier ?? ""
                let when = ev.isAllDay ? String(isoOut.string(from: ev.startDate).prefix(10)) + " 全天" : isoOut.string(from: ev.startDate)
                let loc = (ev.location ?? "").isEmpty ? "" : " @\(ev.location!)"
                return "- [id:\(id)] \(when) | \(ev.title ?? "")\(loc)"
            }.joined(separator: "\n")
        }

        let remDesc: String
        if reminders.isEmpty {
            remDesc = "（无未完成提醒事项）"
        } else {
            remDesc = reminders.prefix(25).map { rem in
                let id = rem.calendarItemIdentifier
                let due: String
                if let comps = rem.dueDateComponents, let d = Calendar.current.date(from: comps) {
                    due = " (截止 \(isoOut.string(from: d)))"
                } else {
                    due = ""
                }
                return "- [id:\(id)] \(rem.title ?? "")\(due)"
            }.joined(separator: "\n")
        }

        let knownFacts = await MainActor.run {
            st.personalFacts.prefix(15).map(\.fact).joined(separator: "；")
        }

        let userPrompt = """
        当前时间：\(nowStr)
        当前应用：\(app.isEmpty ? "未知" : app)

        【用户已有的日历日程】
        \(eventsDesc)

        【用户已有的未完成提醒事项】
        \(remDesc)

        【已知的个人记忆】
        \(knownFacts.isEmpty ? "（暂无）" : knownFacts)

        【用户刚刚说的话】
        \(utterance)
        """

        guard let reply = try? await DeepSeek.chat(
            system: Prompts.extractScheduleAndMemory(),
            user: userPrompt,
            json: true,
            fast: true,
            settings: s
        ) else { return }

        guard let obj = Self.parseJSONObject(reply) else { return }

        var toasts: [String] = []

        // 1. 执行日程与提醒动作
        if let actions = obj["actions"] as? [[String: Any]] {
            for act in actions {
                let conf = (act["confidence"] as? Double) ?? 0.0
                guard conf >= 0.78 else { continue }
                let type = act["type"] as? String ?? ""
                if let msg = await executeAction(type: type, act: act, utterance: utterance, existingEvents: events, existingReminders: reminders) {
                    toasts.append(msg)
                }
            }
        }

        // 2. 记录长期个人记忆（去重）
        if let facts = obj["facts"] as? [[String: Any]] {
            await MainActor.run {
                for f in facts {
                    let text = (f["fact"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let cat = (f["category"] as? String ?? "个人记忆").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text.count >= 4, text.count <= 80 else { continue }
                    let dup = st.personalFacts.contains { $0.fact == text || $0.fact.contains(text) || text.contains($0.fact) }
                    if !dup {
                        st.personalFacts.insert(PersonalFact(fact: text, category: cat.isEmpty ? "个人记忆" : cat), at: 0)
                        if st.personalFacts.count > 80 {
                            st.personalFacts = Array(st.personalFacts.prefix(80))
                        }
                    }
                }
            }
        }

        if let firstToast = toasts.first {
            let finalToast = toasts.count > 1 ? "\(firstToast) 等 \(toasts.count) 项" : firstToast
            await MainActor.run {
                self.lastStatus = finalToast
                self.onActionToast?(finalToast)
            }
        }
    }

    private func ensureCalendarAuth() async -> Bool {
        if calendarAuthorized { return true }
        return await requestCalendarAccess()
    }

    private func ensureReminderAuth() async -> Bool {
        if reminderAuthorized { return true }
        return await requestReminderAccess()
    }

    private func executeAction(
        type: String,
        act: [String: Any],
        utterance: String,
        existingEvents: [EKEvent],
        existingReminders: [EKReminder]
    ) async -> String? {
        switch type {
        case "create_event":
            guard await ensureCalendarAuth() else { return "需要日历权限才能自动写入日程" }
            let title = (act["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty,
                  let startStr = act["start_iso"] as? String,
                  let parsed = Self.parseLocalDate(startStr) else { return nil }
            let isAllDay = (act["is_all_day"] as? Bool) ?? parsed.isDateOnly
            let durationMin = max(15, (act["duration_minutes"] as? Int) ?? 60)
            let location = (act["location"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            // 防重复写入：若同一天已有同名日程，跳过
            let cal = Calendar.current
            if existingEvents.contains(where: {
                ($0.title ?? "").caseInsensitiveCompare(title) == .orderedSame
                    && cal.isDate($0.startDate, inSameDayAs: parsed.date)
            }) {
                return nil
            }

            let ev = EKEvent(eventStore: store)
            ev.calendar = store.defaultCalendarForNewEvents
            ev.title = title
            ev.isAllDay = isAllDay
            ev.startDate = parsed.date
            ev.endDate = isAllDay ? parsed.date : parsed.date.addingTimeInterval(Double(durationMin) * 60)
            if !location.isEmpty { ev.location = location }
            ev.notes = "由 noType 根据语音自动添加\n原话：\(utterance)"
            ev.addAlarm(EKAlarm(relativeOffset: isAllDay ? 9 * 3600 : -1800))

            do {
                try store.save(ev, span: .thisEvent, commit: true)
                let whenText = Self.friendlyDate(parsed.date, isAllDay: isAllDay)
                _ = await ensureReminderAuth()
                let rid = LinkedReminder.create(in: store, title: title, start: parsed.date, allDay: isAllDay, notes: ev.notes ?? "")
                var record = MemoryAction(
                    kind: .createdEvent,
                    title: title,
                    detail: whenText + (location.isEmpty ? "" : " · \(location)"),
                    sourceQuote: utterance,
                    eventIdentifier: ev.eventIdentifier,
                    startDate: ev.startDate,
                    endDate: ev.endDate,
                    isAllDay: isAllDay,
                    location: location
                )
                record.reminderIdentifier = rid
                await recordAction(record)
                return (rid == nil ? "已写入日历：" : "已写入日历和提醒：") + "\(whenText) \(title)"
            } catch {
                NSLog("[MemoryAssistant] 保存日历失败：%@", error.localizedDescription)
                return nil
            }

        case "cancel_event":
            guard await ensureCalendarAuth() else { return nil }
            let targetId = (act["target_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetTitle = (act["target_title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let event: EKEvent? = (!targetId.isEmpty ? store.event(withIdentifier: targetId) : nil)
                ?? existingEvents.first { ev in
                    guard !targetTitle.isEmpty, let t = ev.title else { return false }
                    return t.localizedCaseInsensitiveContains(targetTitle) || targetTitle.localizedCaseInsensitiveContains(t)
                }
            guard let ev = event else { return nil }
            let title = ev.title ?? targetTitle
            let start = ev.startDate ?? Date()
            let end = ev.endDate ?? start.addingTimeInterval(3600)
            let allDay = ev.isAllDay
            let loc = ev.location ?? ""
            let whenText = Self.friendlyDate(start, isAllDay: allDay)
            do {
                let rid = await linkedReminder(of: ev.eventIdentifier)
                try store.remove(ev, span: .thisEvent, commit: true)
                LinkedReminder.remove(in: store, id: rid)
                let record = MemoryAction(
                    kind: .cancelledEvent,
                    title: title,
                    detail: "原定 \(whenText)",
                    sourceQuote: utterance,
                    eventIdentifier: nil,
                    startDate: start,
                    endDate: end,
                    isAllDay: allDay,
                    location: loc
                )
                await recordAction(record)
                return "已取消日历行程：\(title)"
            } catch {
                NSLog("[MemoryAssistant] 取消日历失败：%@", error.localizedDescription)
                return nil
            }

        case "update_event":
            guard await ensureCalendarAuth() else { return nil }
            let targetId = (act["target_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetTitle = (act["target_title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let event: EKEvent? = (!targetId.isEmpty ? store.event(withIdentifier: targetId) : nil)
                ?? existingEvents.first { ev in
                    guard !targetTitle.isEmpty, let t = ev.title else { return false }
                    return t.localizedCaseInsensitiveContains(targetTitle) || targetTitle.localizedCaseInsensitiveContains(t)
                }
            guard let ev = event,
                  let newStartStr = act["new_start_iso"] as? String,
                  let parsed = Self.parseLocalDate(newStartStr) else { return nil }
            let duration = max(1800, ev.endDate.timeIntervalSince(ev.startDate))
            let isAllDay = (act["is_all_day"] as? Bool) ?? parsed.isDateOnly
            if let newTitle = act["new_title"] as? String, !newTitle.trimmingCharacters(in: .whitespaces).isEmpty {
                ev.title = newTitle.trimmingCharacters(in: .whitespaces)
            }
            ev.isAllDay = isAllDay
            ev.startDate = parsed.date
            ev.endDate = isAllDay ? parsed.date : parsed.date.addingTimeInterval(duration)
            do {
                try store.save(ev, span: .thisEvent, commit: true)
                let whenText = Self.friendlyDate(parsed.date, isAllDay: isAllDay)
                let rid = await linkedReminder(of: ev.eventIdentifier)
                LinkedReminder.move(in: store, id: rid, title: ev.title ?? targetTitle, start: parsed.date, allDay: isAllDay)
                var record = MemoryAction(
                    kind: .updatedEvent,
                    title: ev.title ?? targetTitle,
                    detail: "改至 \(whenText)",
                    sourceQuote: utterance,
                    eventIdentifier: ev.eventIdentifier,
                    startDate: ev.startDate,
                    endDate: ev.endDate,
                    isAllDay: isAllDay,
                    location: ev.location ?? ""
                )
                record.reminderIdentifier = rid
                await recordAction(record)
                return "已更新日程：\(ev.title ?? "") → \(whenText)"
            } catch {
                return nil
            }

        case "create_reminder":
            guard await ensureReminderAuth() else { return "需要提醒事项权限才能自动添加待办" }
            let title = (act["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            if existingReminders.contains(where: { ($0.title ?? "").caseInsensitiveCompare(title) == .orderedSame }) {
                return nil
            }
            let rem = EKReminder(eventStore: store)
            rem.calendar = store.defaultCalendarForNewReminders()
            rem.title = title
            rem.notes = "由 noType 根据语音自动添加\n原话：\(utterance)"
            var detailText = "提醒事项"
            var dueDate: Date? = nil
            if let dueStr = act["due_iso"] as? String, let parsed = Self.parseLocalDate(dueStr) {
                dueDate = parsed.date
                let comps: Set<Calendar.Component> = parsed.isDateOnly ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
                rem.dueDateComponents = Calendar.current.dateComponents(comps, from: parsed.date)
                if !parsed.isDateOnly {
                    rem.addAlarm(EKAlarm(absoluteDate: parsed.date))
                }
                detailText = Self.friendlyDate(parsed.date, isAllDay: parsed.isDateOnly)
            }
            do {
                try store.save(rem, commit: true)
                let record = MemoryAction(
                    kind: .createdReminder,
                    title: title,
                    detail: detailText,
                    sourceQuote: utterance,
                    eventIdentifier: rem.calendarItemIdentifier,
                    startDate: dueDate
                )
                await recordAction(record)
                return "已加提醒事项：\(title)"
            } catch {
                NSLog("[MemoryAssistant] 保存提醒事项失败：%@", error.localizedDescription)
                return nil
            }

        case "complete_reminder", "cancel_reminder":
            guard await ensureReminderAuth() else { return nil }
            let targetId = (act["target_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetTitle = (act["target_title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let found = existingReminders.first { $0.calendarItemIdentifier == targetId }
                ?? existingReminders.first { rem in
                    guard !targetTitle.isEmpty, let t = rem.title else { return false }
                    return t.localizedCaseInsensitiveContains(targetTitle) || targetTitle.localizedCaseInsensitiveContains(t)
                }
            guard let rem = found else { return nil }
            let title = rem.title ?? targetTitle
            do {
                if type == "cancel_reminder" {
                    try store.remove(rem, commit: true)
                } else {
                    rem.isCompleted = true
                    try store.save(rem, commit: true)
                }
                let record = MemoryAction(
                    kind: .completedReminder,
                    title: title,
                    detail: type == "cancel_reminder" ? "已取消提醒" : "已标为完成",
                    sourceQuote: utterance,
                    eventIdentifier: rem.calendarItemIdentifier
                )
                await recordAction(record)
                return type == "cancel_reminder" ? "已取消提醒：\(title)" : "已完成提醒：\(title)"
            } catch {
                return nil
            }

        default:
            return nil
        }
    }

    @MainActor
    private func linkedReminder(of eventID: String?) -> String? { LinkedReminder.id(forEvent: eventID, in: st.memoryActions) }

    @MainActor
    private func recordAction(_ action: MemoryAction) {
        st.memoryActions.insert(action, at: 0)
        if st.memoryActions.count > 100 {
            st.memoryActions = Array(st.memoryActions.prefix(100))
        }
    }

    /// 一键撤销自动操作（撤销新建 → 删除；撤销取消 → 重新恢复到日历）
    @MainActor
    func undo(_ action: MemoryAction) {
        guard let idx = st.memoryActions.firstIndex(where: { $0.id == action.id }), !action.undone else { return }
        switch action.kind {
        case .createdEvent:
            if let id = action.eventIdentifier, let ev = store.event(withIdentifier: id) {
                try? store.remove(ev, span: .thisEvent, commit: true)
            }
            LinkedReminder.remove(in: store, id: action.reminderIdentifier)
            st.memoryActions[idx].undone = true
        case .cancelledEvent:
            if let start = action.startDate {
                let ev = EKEvent(eventStore: store)
                ev.calendar = store.defaultCalendarForNewEvents
                ev.title = action.title
                ev.isAllDay = action.isAllDay
                ev.startDate = start
                ev.endDate = action.endDate ?? start.addingTimeInterval(3600)
                if !action.location.isEmpty { ev.location = action.location }
                ev.notes = "从 noType 恢复"
                try? store.save(ev, span: .thisEvent, commit: true)
                st.memoryActions[idx].eventIdentifier = ev.eventIdentifier
                st.memoryActions[idx].reminderIdentifier = LinkedReminder.create(in: store, title: action.title, start: start, allDay: action.isAllDay, notes: "从 noType 恢复")
            }
            st.memoryActions[idx].undone = true
        case .createdReminder:
            if let id = action.eventIdentifier,
               let rem = store.calendarItem(withIdentifier: id) as? EKReminder {
                try? store.remove(rem, commit: true)
            }
            st.memoryActions[idx].undone = true
        case .completedReminder:
            if let id = action.eventIdentifier,
               let rem = store.calendarItem(withIdentifier: id) as? EKReminder {
                rem.isCompleted = false
                try? store.save(rem, commit: true)
            }
            st.memoryActions[idx].undone = true
        case .updatedEvent:
            st.memoryActions[idx].undone = true
        }
    }

    private static func parseLocalDate(_ str: String) -> (date: Date, isDateOnly: Bool)? {
        let s = str.trimmingCharacters(in: .whitespacesAndNewlines)
        let f1 = DateFormatter()
        f1.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            f1.dateFormat = fmt
            if let d = f1.date(from: s) { return (d, false) }
        }
        f1.dateFormat = "yyyy-MM-dd"
        if let d = f1.date(from: s) { return (d, true) }
        return nil
    }

    private static func friendlyDate(_ date: Date, isAllDay: Bool) -> String {
        let cal = Calendar.current
        let dayPart: String
        if cal.isDateInToday(date) { dayPart = "今天" }
        else if cal.isDateInTomorrow(date) { dayPart = "明天" }
        else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "M月d日"
            dayPart = f.string(from: date)
        }
        if isAllDay { return dayPart }
        let tf = DateFormatter()
        tf.dateFormat = "HH:mm"
        return "\(dayPart) \(tf.string(from: date))"
    }

    private static func parseJSONObject(_ raw: String) -> [String: Any]? {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = body.firstIndex(of: "{"), let b = body.lastIndex(of: "}"), a < b {
            body = String(body[a...b])
        }
        return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
    }
}
