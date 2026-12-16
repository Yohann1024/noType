import EventKit

/// 日程在「提醒事项」里的同名分身：建日程时一起建，取消、改期、撤销时一起动（macOS 和 iOS 共用）
enum LinkedReminder {
    static func create(in store: EKEventStore, title: String, start: Date, allDay: Bool, notes: String) -> String? {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess,
              let list = store.defaultCalendarForNewReminders() else { return nil }
        let rem = EKReminder(eventStore: store)
        rem.calendar = list
        rem.title = title
        rem.notes = notes
        setDue(rem, start, allDay)
        do {
            try store.save(rem, commit: true)
            return rem.calendarItemIdentifier
        } catch {
            NSLog("[LinkedReminder] 保存失败：%@", error.localizedDescription)
            return nil
        }
    }

    static func move(in store: EKEventStore, id: String?, title: String, start: Date, allDay: Bool) {
        guard let rem = find(store, id) else { return }
        rem.title = title
        setDue(rem, start, allDay)
        try? store.save(rem, commit: true)
    }

    static func remove(in store: EKEventStore, id: String?) {
        guard let rem = find(store, id) else { return }
        try? store.remove(rem, commit: true)
    }

    /// 日程对应的提醒。改期会产生新记录，取最近一条带提醒的
    static func id(forEvent eventID: String?, in actions: [MemoryAction]) -> String? {
        guard let eventID, !eventID.isEmpty else { return nil }
        return actions.first { $0.eventIdentifier == eventID && $0.reminderIdentifier != nil }?.reminderIdentifier
    }

    private static func find(_ store: EKEventStore, _ id: String?) -> EKReminder? {
        guard let id else { return nil }
        return store.calendarItem(withIdentifier: id) as? EKReminder
    }

    private static func setDue(_ rem: EKReminder, _ d: Date, _ allDay: Bool) {
        let c: Set<Calendar.Component> = allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
        rem.dueDateComponents = Calendar.current.dateComponents(c, from: d)
        rem.alarms?.forEach(rem.removeAlarm)
        if !allDay { rem.addAlarm(EKAlarm(absoluteDate: d)) }
    }
}
